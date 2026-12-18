import AVFoundation
import Foundation

/// What the Python helper did, in Swift: list the bands, describe a
/// recording, find its band and songs and guess their names, and learn or
/// identify songs with a band's song library (ported from musicbiz's
/// helper.py and cli.py).
public enum Analyzer {
    /// Runs slow work off the caller's thread (the main one, in the app).
    public static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    // MARK: bands

    public static func bands(library: URL = Library.standardURL) -> BandList {
        let bands = BandSettings.listBands(library: library).compactMap { id -> Band? in
            guard let s = try? BandSettings.load(band: id, library: library) else { return nil }
            return Band(id: id, name: s.name, publishDir: s.publishDir,
                        channels: s.channels.map { .init(channel: $0.channel, name: $0.name, roles: $0.roles) })
        }
        return BandList(bands: bands, setups: BandSettings.listSetups(library: library))
    }

    // MARK: describe

    /// The recording's tracks, name and date, without listening to it.
    public static func describe(_ dirs: [URL]) throws -> RecordingDescription {
        describe(try R16Recording(dirs), settings: nil)
    }

    static func describe(_ rec: R16Recording, settings: BandSettings?) -> RecordingDescription {
        let chans = Dictionary((settings?.channels ?? []).map { ($0.channel, $0) }, uniquingKeysWith: { a, _ in a })
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let name = rec.defaultName
        var tracks: [RecordingDescription.Track] = []
        for part in rec.parts {
            for ch in part.project.files.keys.sorted() {
                tracks.append(.init(channel: ch, name: chans[ch]?.name, pan: chans[ch]?.pan, partStart: part.start, file: part.project.files[ch]!.path,
                                    duration: ((part.project.durations[ch] ?? 0) * 1000).rounded() / 1000))
            }
        }
        return RecordingDescription(sessionName: name, date: String(name.prefix(10)), recorded: f.string(from: rec.first.recorded),
                                    r16Project: rec.first.name, duration: (rec.duration * 1000).rounded() / 1000,
                                    parts: rec.parts.map { .init(start: $0.start, dir: $0.project.root.path) }, tracks: tracks)
    }

    // MARK: analyze

    /// Finds the band (unless given; "none" for no band), the songs and their
    /// names. `progress` (0…1) reports how far recognising the band has got.
    public static func analyze(_ dirs: [URL], band: String?, setup: String? = nil, guess: Bool = true,
                               library: URL = Library.standardURL,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) throws -> Analysis {
        let rec = try R16Recording(dirs)
        let setup = BandSettings.chooseSetup(tracks: rec.first.trackNumbers, requested: setup, library: library)
        let envelopes = try Self.envelopes(rec)
        var tried: [Analysis.Tried] = []
        var settings: BandSettings?, songs: [Detect.Song], guesses: [SongGuess] = []
        // Without a band, the setup still names and pans the tracks.
        let noBand = try BandSettings.none(setup: setup, library: library).fitted(to: rec.channels)
        if band == "none" {
            songs = try detect(rec, envelopes, noBand)
        } else if let band {
            let s = try BandSettings.load(band: band, setup: setup, library: library).fitted(to: rec.channels)
            settings = s
            songs = try detect(rec, envelopes, s)
            if guess { guesses = try guessNames(rec, s, songs) }
        } else {
            let candidates = BandSettings.listBands(library: library)
                .compactMap { try? BandSettings.load(band: $0, setup: setup, library: library).fitted(to: rec.channels) }
                .filter { !$0.songLibrary.songs().isEmpty }
            var results: [(BandSettings, [Detect.Song], [SongGuess], Int)] = []
            for (k, s) in candidates.enumerated() {
                let share = 1 / Double(candidates.count)
                let sg = try detect(rec, envelopes, s)
                progress((Double(k) + 0.3) * share)
                let gs = try guessNames(rec, s, sg) { f in progress((Double(k) + 0.3 + 0.7 * f) * share) }
                let confident = gs.filter { $0.level == "confident" }.count
                results.append((s, sg, gs, confident))
                tried.append(.init(band: s.band, name: s.name, confident: confident))
            }
            let order = results.indices.sorted { results[$0].3 > results[$1].3 }
            tried = order.map { tried[$0] }
            let best = order.first.map { results[$0].3 } ?? 0
            let runnerUp = order.count > 1 ? results[order[1]].3 : 0
            if let top = order.first, best >= 2, best >= 2 * runnerUp {
                (settings, songs, guesses) = (results[top].0, results[top].1, results[top].2)
            } else {   // not recognised: find the songs with the default settings, no names
                songs = try detect(rec, envelopes, noBand)
            }
        }
        progress(1)
        let d = describe(rec, settings: settings ?? noBand)
        let out = songs.enumerated().map { i, s -> Analysis.Song in
            let g = i < guesses.count ? guesses[i] : nil
            let level = g?.level ?? "none"
            return .init(start: (s.start * 1000).rounded() / 1000, end: (s.end * 1000).rounded() / 1000,
                         name: level != "none" ? g?.name ?? "untitled \(i + 1)" : "untitled \(i + 1)", guess: level)
        }
        return Analysis(band: settings?.band, bandName: settings?.name, setup: setup, bandsTried: tried,
                        sessionName: d.sessionName, date: d.date, recorded: d.recorded, r16Project: d.r16Project,
                        duration: d.duration, parts: d.parts, tracks: d.tracks, songs: out)
    }

    /// Each channel's loudness envelope on the recording's timeline (dBFS per
    /// 0.5 s; −100 where it has no audio), all the same length.
    static func envelopes(_ rec: R16Recording) throws -> [Int: [Float]] {
        let w = Balance.windowSeconds
        let channels = rec.channels
        final class Box: @unchecked Sendable { var out: [Int: [Float]] = [:]; var error: Error?; let lock = NSLock() }
        let box = Box()
        DispatchQueue.concurrentPerform(iterations: channels.count) { i in
            let ch = channels[i]
            do {
                var env: [Float] = []
                for piece in rec.pieces(ch) {
                    // Windows on the recording's timeline: a later part starting part way
                    // into one gets that much silence first (as musicbiz's TimelineAudio).
                    let sr = try AVAudioFile(forReading: piece.url).fileFormat.sampleRate
                    let win = Int((w * sr).rounded()), frame = Int((piece.position * sr).rounded())
                    let l = try Loudness.load(piece.url, lead: frame % win).db
                    let at = frame / win
                    if env.count < at { env += [Float](repeating: -100, count: at - env.count) }
                    env = Array(env.prefix(at)) + l
                }
                box.lock.withLock { box.out[ch] = env }
            } catch {
                box.lock.withLock { box.error = error }
            }
        }
        if let e = box.error { throw e }
        let n = box.out.values.map(\.count).max() ?? 0
        return box.out.mapValues { $0 + [Float](repeating: -100, count: n - $0.count) }
    }

    /// The songs, from the tracks with the detection roles (else every track).
    static func detect(_ rec: R16Recording, _ envelopes: [Int: [Float]], _ s: BandSettings) throws -> [Detect.Song] {
        let roles = Set(s.detectionRoles)
        var chans = s.channels.filter { !roles.isDisjoint(with: $0.roles) && envelopes[$0.channel] != nil }.map(\.channel)
        if chans.isEmpty { chans = envelopes.keys.sorted() }
        let all = envelopes.keys.sorted().map { envelopes[$0]! }
        return Detect.findSongs(chans.map { envelopes[$0]! }, s.detection, duration: rec.duration, all: all)
    }

    /// Names for the songs from the band's library, where it's sure enough.
    static func guessNames(_ rec: R16Recording, _ s: BandSettings, _ songs: [Detect.Song],
                           progress: @escaping @Sendable (Double) -> Void = { _ in }) throws -> [SongGuess] {
        let lib = s.songLibrary
        guard !lib.songs().isEmpty else { return [] }
        // The band's tracks, else every track (a setup's channels needn't be
        // the R16 tracks recorded: stereo-mics' 0-1 can be tracks 7-8).
        var pieces = s.channels.map { rec.pieces($0.channel) }.filter { !$0.isEmpty }
        if pieces.isEmpty { pieces = rec.channels.map { rec.pieces($0) }.filter { !$0.isEmpty } }
        guard !pieces.isEmpty else { return [] }
        final class Box: @unchecked Sendable {
            var out: [SongGuess?]; var done = 0; var error: Error?; let lock = NSLock()
            init(_ n: Int) { out = Array(repeating: nil, count: n) }
        }
        let box = Box(songs.count)
        DispatchQueue.concurrentPerform(iterations: songs.count) { i in
            do {
                let readers = try pieces.map { try TimelineReader($0) }   // a reader per thread
                let print = try TimelineReader.soundprint(readers, start: songs[i].start, end: songs[i].end)
                let g = lib.guess(print)
                let n = box.lock.withLock { box.out[i] = g; box.done += 1; return box.done }
                progress(Double(n) / Double(songs.count))
            } catch {
                box.lock.withLock { box.error = error }
            }
        }
        if let e = box.error { throw e }
        return box.out.map { $0 ?? SongGuess(name: nil, cost: .infinity, margin: 0, level: "none") }
    }

    // MARK: learn and identify

    public static func readers(_ tracks: [[LearnRequest.Piece]]) throws -> [TimelineReader] {
        let r = try tracks.filter { !$0.isEmpty }.map { pieces in
            try TimelineReader(pieces.map { AudioPiece(url: URL(filePath: $0.path), position: $0.position, length: $0.length, offset: $0.offset) })
        }
        guard !r.isEmpty else { throw JamError("no audio") }
        return r
    }

    /// Adds the songs to the band's library, replacing what was learned from the same group before.
    public static func learn(_ req: LearnRequest, library: URL = Library.standardURL) throws -> LearnResult {
        let s = try BandSettings.load(band: req.band, setup: req.setup, library: library)
        let tracks = try readers(req.tracks)
        let lib = s.songLibrary
        lib.removeGroup(req.group)
        var learned: [String] = [], skipped: [String] = []
        for song in req.songs {
            let print = try TimelineReader.soundprint(tracks, start: song.start, end: song.end)
            let ok = try lib.add(name: song.name, source: String(format: "%@@%.2f", req.group, song.start), print: print, group: req.group)
            if ok { learned.append(song.name) } else { skipped.append(song.name) }
        }
        try lib.pruneIndex()
        return LearnResult(learned: learned, skipped: skipped)
    }

    /// Which known songs a stretch of a session sounds like.
    public static func identify(_ req: IdentifyRequest, library: URL = Library.standardURL) throws -> IdentifyResult {
        let s = try BandSettings.load(band: req.band, setup: req.setup, library: library)
        let print = try TimelineReader.soundprint(try readers(req.tracks), start: req.start, end: req.end)
        let lib = s.songLibrary
        let ranked = lib.ranked(print, excludeGroup: req.excludeGroup)
        let g = lib.guess(ranked: ranked)
        return IdentifyResult(matches: ranked.prefix(req.count).map { .init(name: $0.name, cost: ($0.cost * 10000).rounded() / 10000) },
                              guess: g.level != "none" ? g.name : nil, level: g.level,
                              margin: g.margin.isFinite ? (g.margin * 10000).rounded() / 10000 : nil)
    }
}
