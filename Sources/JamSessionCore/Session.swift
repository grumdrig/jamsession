import Foundation

/// A session: one recording (a band practice), its mix, and the songs in it.
/// Stored as `session.json` in a `.jamsession` package (see `SessionPackage`).
public struct Session: Codable, Sendable, Equatable {
    public var format = Session.currentFormat
    /// The session's identity, e.g. "2026-12-05-practice". Fixed at import:
    /// the library files the session's songs under it.
    public var name: String
    public var date: String                 // YYYY-MM-DD
    public var title: String?               // the album's title (its folder's name too); default: name
    public var notes: String?               // public notes about the recording
    public var band: String?                // band id, e.g. "jacks-and-aces"
    public var setup: String?               // recording setup, e.g. "stereo-mics"
    /// The album folder it was last published to (moved from if the title changes).
    public var destination: String?
    public var disc: Int?                   // for albums made of several sessions
    public var sources: [String] = []       // the R16 folders it was imported from
    public var r16Project: String?          // the project name stored on the R16
    public var created: Date?
    public var tracks: [Track] = []
    public var master = MasterMix()
    public var songs: [Song] = []
    /// Whether the window shows the song list (restored when it's opened).
    public var showSongList: Bool?

    /// 2: a stereo pair's level and balance are its upper track's level and pan.
    public static let currentFormat = 2

    /// The album's title (and, without the characters folders can't have, its folder's name).
    public var albumTitle: String { title.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? name }

    public init(name: String, date: String) {
        self.name = name
        self.date = date
    }

    public struct Track: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var channel: Int?            // R16 input (0-based)
        public var instrument: Instrument?  // nil: guessed from the name
        public var clips: [Clip] = []
        public var mix = TrackMix()
        /// The other half of a stereo pair this track is linked with (its ID):
        /// changing one's settings changes the other's.
        public var link: String?

        public init(id: String = makeID(6), name: String, channel: Int? = nil, clips: [Clip] = []) {
            self.id = id; self.name = name; self.channel = channel; self.clips = clips
        }

        /// The track's instrument, as set or guessed from its name.
        public var shownInstrument: Instrument { instrument ?? Instrument.guess(name) }
    }

    public enum Instrument: String, Codable, Sendable, CaseIterable {
        case guitar, bass, drums, vocals, keys, other

        public static func guess(_ name: String) -> Instrument {
            let n = name.lowercased()
            func has(_ words: String...) -> Bool { words.contains { n.contains($0) } }
            if has("bass") { return .bass }
            if has("guitar", "gtr") { return .guitar }
            if has("drum", "kick", "snare", "overhead", "hat", "tom", "cymbal", "kit") { return .drums }
            if has("vocal", "vox", "voice", "sing", "mic") { return .vocals }
            if has("key", "piano", "synth", "organ", "rhodes") { return .keys }
            return .other
        }
    }

    /// A piece of an audio file in the package, placed on the session's timeline.
    public struct Clip: Codable, Sendable, Equatable {
        public var file: String             // relative to the package, e.g. recording/AUDIO/MONO-000.flac
        public var position: Double = 0     // seconds on the timeline
        public var offset: Double = 0       // seconds into the file
        public var length: Double?          // seconds; nil = to the end of the file

        public init(file: String, position: Double = 0, offset: Double = 0, length: Double? = nil) {
            self.file = file; self.position = position; self.offset = offset; self.length = length
        }
    }

    public struct Song: Codable, Sendable, Equatable, Identifiable {
        /// Stable identity, written to the MP3 as its soundmound_id tag, so a
        /// re-export replaces the published song (and keeps its plays and votes).
        public var id: String
        public var name: String
        public var start: Double
        public var end: Double
        public var nameGuessed = false      // a guess from the song library, to confirm
        public var fingerprint = true       // add to the band's song library
        public var share = true             // export and publish
        /// Seconds the published song fades in over at its start, and out at its end.
        public var fadeIn = 1.0
        public var fadeOut = 1.0
        /// Per-track changes for this song, by track id.
        public var tracks: [String: SongTrack] = [:]
        public var published: Published?

        public init(id: String = makeID(10), name: String, start: Double, end: Double) {
            self.id = id; self.name = name; self.start = start; self.end = end
        }

        public var length: Double { end - start }
    }

    /// A track's settings in one song. The level is an offset on the track's
    /// session level (so turning a track up for the session turns it up in
    /// every song); the other settings, when set, replace the session's
    /// (when not set, the song follows the session).
    public struct SongTrack: Codable, Sendable, Equatable {
        public var gainDB: Float = 0        // added to the track's level in this song
        public var start: Double?           // the track comes in here (cut what's before)
        public var end: Double?             // and goes out here (cut late noodling)
        public var pan: Float?
        public var compression: Float?
        public var makeUpDB: Float?
        public var ratio: Float?
        public var attackMS: Float?
        public var releaseMS: Float?
        public var gate: Float?
        public var ambience: Float?
        public var reverb: Float?
        public var mute: Bool?
        /// The EQ's bands in this song (nil: the session's).
        public var eqBands: [EQBand]?
        /// The EQ as saved before the knobs were the 8-band EQ's (decoding only).
        public var legacyEQ: LegacyEQ?
        public init() {}

        /// The track's mix in this song, given its session mix.
        public func mix(over base: TrackMix) -> TrackMix {
            var m = base
            m.gainDB += gainDB
            for (k, o) in Self.overrides { if let v = self[keyPath: o] { m[keyPath: k] = v } }
            if let mute { m.mute = mute }
            if let eqBands { m.bands = eqBands }
            return m
        }

        /// Each song setting that replaces a session setting.
        nonisolated(unsafe) public static let overrides: [(WritableKeyPath<TrackMix, Float>, WritableKeyPath<SongTrack, Float?>)] = [
            (\.pan, \.pan),
            (\.compression, \.compression), (\.gate, \.gate), (\.ambience, \.ambience), (\.reverb, \.reverb),
            (\.makeUpDB, \.makeUpDB), (\.ratio, \.ratio), (\.attackMS, \.attackMS), (\.releaseMS, \.releaseMS),
        ]

        public static func override(for key: WritableKeyPath<TrackMix, Float>) -> WritableKeyPath<SongTrack, Float?>? {
            overrides.first { $0.0 == key }?.1
        }
    }

    /// Where a song was last exported to.
    public struct Published: Codable, Sendable, Equatable {
        public var path: String
        public var date: Date
        public init(path: String, date: Date) { self.path = path; self.date = date }
    }
}

/// A random ID of URL-safe base64 characters, like snowmound.com's song IDs.
public func makeID(_ length: Int) -> String {
    let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
    return String((0..<length).map { _ in chars.randomElement()! })
}

// Decoding fills in defaults for missing keys, so older files keep loading as
// the format grows.
extension Session {
    enum CodingKeys: String, CodingKey {
        case format, name, date, title, notes, band, setup, destination, disc, sources
        case r16Project = "r16_project", created, tracks, master, songs
        case showSongList = "show_song_list"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(Int.self, forKey: .format) ?? 1
        if format > Session.currentFormat {
            throw JamError("this session was saved by a newer Jam Session (format \(format))")
        }
        name = try c.decode(String.self, forKey: .name)
        date = try c.decode(String.self, forKey: .date)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        band = try c.decodeIfPresent(String.self, forKey: .band)
        setup = try c.decodeIfPresent(String.self, forKey: .setup)
        destination = try c.decodeIfPresent(String.self, forKey: .destination)
        // Before, the title and the album folder were set separately: no title, the folder's name.
        if title?.isEmpty != false, let d = destination, !d.isEmpty { title = d }
        disc = try c.decodeIfPresent(Int.self, forKey: .disc)
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
        r16Project = try c.decodeIfPresent(String.self, forKey: .r16Project)
        created = try c.decodeIfPresent(Date.self, forKey: .created)
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        master = try c.decodeIfPresent(MasterMix.self, forKey: .master) ?? MasterMix()
        songs = try c.decodeIfPresent([Song].self, forKey: .songs) ?? []
        showSongList = try c.decodeIfPresent(Bool.self, forKey: .showSongList)
        convertLegacyEQ()
        if format < 2 {   // stereo pairs had each half's level, panned hard left and right
            for id in pairs.map({ tracks[$0.upper].id }) {   // (moving tracks changes the indexes)
                guard let u = tracks.firstIndex(where: { $0.id == id }), let l = partner(u), l > u else { continue }
                // Next to each other, the upper first.
                if l != u + 1 { let t = tracks.remove(at: l); tracks.insert(t, at: u + 1) }
                pairUp(u, u + 1)
            }
            format = Session.currentFormat
        }
    }

    /// Saved when the EQ knobs were a separate 3-band EQ (and the 8-band EQ
    /// was switched on instead): each song's EQ as it sounded, as eight bands.
    mutating func convertLegacyEQ() {
        for ti in tracks.indices {
            let id = tracks[ti].id
            if let base = tracks[ti].mix.legacyEQ {
                for i in songs.indices {
                    guard var t = songs[i].tracks[id], let old = t.legacyEQ else { continue }
                    let b = old.bands(over: base)
                    t.eqBands = b == tracks[ti].mix.bands ? nil : b
                    t.legacyEQ = nil
                    songs[i].setTrack(id, t)
                }
                tracks[ti].mix.legacyEQ = nil
            }
            for i in songs.indices where songs[i].tracks[id]?.legacyEQ != nil { songs[i].tracks[id]!.legacyEQ = nil }
        }
    }
}

extension Session.Track {
    enum CodingKeys: String, CodingKey { case id, name, channel, instrument, clips, mix, link }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        channel = try c.decodeIfPresent(Int.self, forKey: .channel)
        instrument = try? c.decodeIfPresent(Session.Instrument.self, forKey: .instrument)   // unknown: guess
        clips = try c.decodeIfPresent([Session.Clip].self, forKey: .clips) ?? []
        mix = try c.decodeIfPresent(TrackMix.self, forKey: .mix) ?? TrackMix()
        link = try c.decodeIfPresent(String.self, forKey: .link)
    }
}

// Stereo pairs: two tracks linked so that changing a setting on one changes
// the other's, except the levels (each has its own) and pans (fixed hard left
// and right: the upper track left).
extension Session {
    /// The index of the track linked with track ti, if any.
    public func partner(_ ti: Int) -> Int? {
        guard tracks.indices.contains(ti), let id = tracks[ti].link else { return nil }
        return tracks.firstIndex { $0.id == id && $0.link == tracks[ti].id }
    }

    /// Links tracks a and b as a stereo pair (unlinking them from any others):
    /// b takes a's effects, sends and mute, and the lower one moves to just
    /// below the upper. The pair has one level and a balance (see `Pair`),
    /// set so each half sounds as it did, panned hard left and right.
    public mutating func link(_ a: Int, _ b: Int) {
        guard a != b, tracks.indices.contains(a), tracks.indices.contains(b) else { return }
        unlink(a); unlink(b)
        let ida = tracks[a].id, idb = tracks[b].id
        tracks[a].link = idb
        tracks[b].link = ida
        let gain = tracks[b].mix.gainDB
        tracks[b].mix = tracks[a].mix
        tracks[b].mix.gainDB = gain
        // Next to each other, the upper first.
        let (u, l) = (min(a, b), max(a, b))
        if l != u + 1 { let t = tracks.remove(at: l); tracks.insert(t, at: u + 1) }
        pairUp(u, u + 1)
    }

    /// A newly linked pair (u above l), from each half's level (in the
    /// session and each song) to the pair's level and balance on u.
    /// `mixesPaired`: the session's already are (only the songs' are each half's).
    mutating func pairUp(_ u: Int, _ l: Int, mixesPaired: Bool = false) {
        let uid = tracks[u].id, lid = tracks[l].id
        var gu = tracks[u].mix.gainDB, gl = tracks[l].mix.gainDB
        if mixesPaired {
            let level = tracks[u].mix.gainDB, b = tracks[u].mix.pan
            gu = level + Self.balanceDB(b, right: false); gl = level + Self.balanceDB(b, right: true)
        }
        let (level, balance) = Self.pairLevel(left: gu, right: gl)
        tracks[u].mix.gainDB = level; tracks[u].mix.pan = balance
        tracks[l].mix.gainDB = 0; tracks[l].mix.pan = 0
        for i in songs.indices {
            var su = songs[i].tracks[uid] ?? SongTrack(), sl = songs[i].tracks[lid] ?? SongTrack()
            let (sLevel, sBalance) = Self.pairLevel(left: gu + su.gainDB, right: gl + sl.gainDB)
            su.gainDB = sLevel - level
            su.pan = abs(sBalance - balance) < 0.0005 ? nil : sBalance
            sl.gainDB = 0; sl.pan = nil
            songs[i].setTrack(uid, su); songs[i].setTrack(lid, sl)
        }
    }

    /// Whether a setting is shared by a stereo pair's halves (all but level
    /// and pan, which are the pair's level and balance, on its upper track).
    public static func linkedSetting(_ key: WritableKeyPath<TrackMix, Float>) -> Bool {
        key != \TrackMix.gainDB && key != \TrackMix.pan
    }

    /// Unlinks a stereo pair: each half keeps the level it had in the pair
    /// (in the session and each song), panned hard left or right.
    public mutating func unlink(_ ti: Int) {
        guard tracks.indices.contains(ti) else { return }
        guard let p = partner(ti) else { tracks[ti].link = nil; return }
        let u = min(ti, p), l = max(ti, p), uid = tracks[u].id, lid = tracks[l].id
        let level = tracks[u].mix.gainDB, b = tracks[u].mix.pan
        let gu = level + Self.balanceDB(b, right: false), gl = level + Self.balanceDB(b, right: true)
        tracks[u].mix.gainDB = gu; tracks[u].mix.pan = -1
        tracks[l].mix.gainDB = gl; tracks[l].mix.pan = 1
        for i in songs.indices {
            var su = songs[i].tracks[uid] ?? SongTrack(), sl = songs[i].tracks[lid] ?? SongTrack()
            let sb = su.pan ?? b, sLevel = level + su.gainDB
            su.gainDB = sLevel + Self.balanceDB(sb, right: false) - gu
            sl.gainDB = sLevel + Self.balanceDB(sb, right: true) - gl
            su.pan = nil; sl.pan = nil
            songs[i].setTrack(uid, su); songs[i].setTrack(lid, sl)
        }
        tracks[u].link = nil; tracks[l].link = nil
    }

    /// A stereo pair's tracks (indexes): the upper's level and pan are the
    /// pair's level and balance; the lower's aren't used.
    public struct Pair: Sendable, Equatable { public var upper, lower: Int }
    public var pairs: [Pair] {
        tracks.indices.compactMap { i in partner(i).flatMap { $0 > i ? Pair(upper: i, lower: $0) : nil } }
    }

    /// A half of a pair's level (dB) at a balance (-1 left ... 1 right): both
    /// full in the middle; toward one side, the other half fades out, to silent.
    public static func balanceDB(_ b: Float, right: Bool) -> Float {
        let f = right ? min(1, 1 + b) : min(1, 1 - b)
        return f <= 0.0001 ? -96 : 20 * log10(f)
    }

    /// The level and balance that give a pair's halves these levels (dB).
    public static func pairLevel(left gl: Float, right gr: Float) -> (level: Float, balance: Float) {
        if gl < gr { return (gr, 1 - pow(10, (gl - gr) / 20)) }
        if gr < gl { return (gl, -(1 - pow(10, (gr - gl) / 20))) }
        return (gl, 0)
    }
}

extension Session.Song {
    enum CodingKeys: String, CodingKey {
        case id, name, start, end, nameGuessed = "name_guessed", fingerprint, share, tracks, published
        case fadeIn = "fade_in", fadeOut = "fade_out"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        nameGuessed = try c.decodeIfPresent(Bool.self, forKey: .nameGuessed) ?? false
        fingerprint = try c.decodeIfPresent(Bool.self, forKey: .fingerprint) ?? true
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 1
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 1
        share = try c.decodeIfPresent(Bool.self, forKey: .share) ?? true
        tracks = try c.decodeIfPresent([String: Session.SongTrack].self, forKey: .tracks) ?? [:]
        published = try c.decodeIfPresent(Session.Published.self, forKey: .published)
    }
}

extension Session.SongTrack {
    enum CodingKeys: String, CodingKey {
        case gainDB = "gain_db", start, end, pan
        case compression, gate, ambience, reverb, mute
        case eqBands = "eq_bands"
        case makeUpDB = "make_up_db", ratio, attackMS = "attack_ms", releaseMS = "release_ms"
    }
    /// Saved before the EQ knobs were the 8-band EQ's.
    enum LegacyKeys: String, CodingKey { case lowDB = "low_db", midDB = "mid_db", highDB = "high_db", advancedEQ = "advanced_eq" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gainDB = try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0
        start = try c.decodeIfPresent(Double.self, forKey: .start)
        end = try c.decodeIfPresent(Double.self, forKey: .end)
        pan = try c.decodeIfPresent(Float.self, forKey: .pan)
        compression = try c.decodeIfPresent(Float.self, forKey: .compression)
        // Saved before make-up gain was its own setting: the knob's, with the song's compression.
        makeUpDB = try c.decodeIfPresent(Float.self, forKey: .makeUpDB) ?? compression.map(DynamicsSettings.makeUp(for:))
        ratio = try c.decodeIfPresent(Float.self, forKey: .ratio)
        attackMS = try c.decodeIfPresent(Float.self, forKey: .attackMS)
        releaseMS = try c.decodeIfPresent(Float.self, forKey: .releaseMS)
        gate = try c.decodeIfPresent(Float.self, forKey: .gate)
        ambience = try c.decodeIfPresent(Float.self, forKey: .ambience)
        reverb = try c.decodeIfPresent(Float.self, forKey: .reverb)
        mute = try c.decodeIfPresent(Bool.self, forKey: .mute)
        eqBands = try c.decodeIfPresent([EQBand].self, forKey: .eqBands)
        // As it might have been saved before (the session decides, by its tracks' mixes).
        let l = try decoder.container(keyedBy: LegacyKeys.self)
        legacyEQ = LegacyEQ(low: try l.decodeIfPresent(Float.self, forKey: .lowDB),
                            mid: try l.decodeIfPresent(Float.self, forKey: .midDB),
                            high: try l.decodeIfPresent(Float.self, forKey: .highDB),
                            advanced: try l.decodeIfPresent(Bool.self, forKey: .advancedEQ),
                            bands: eqBands)
    }
}

/// A session on disk: a `.jamsession` folder (a document package in Finder).
///
///     session.json   the Session
///     recording/     the recording as it came from the R16, each WAV as FLAC
///
/// Caches (waveform peaks) live in ~/Library/Caches/JamSession, not in the
/// package: saving through the document system keeps only what it read.
public enum SessionPackage {
    public static let fileExtension = "jamsession"
    public static let sessionFile = "session.json"
    public static let recordingDir = "recording"

    public static func read(_ package: URL) throws -> Session {
        try decode(Data(contentsOf: package.appending(path: sessionFile)), from: package.lastPathComponent)
    }

    /// Saves the session, replacing session.json in one step.
    public static func write(_ session: Session, to package: URL) throws {
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try encode(session).write(to: package.appending(path: sessionFile), options: .atomic)
    }

    public static func decode(_ data: Data, from name: String = sessionFile) throws -> Session {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(Session.self, from: data) }
        catch let e as DecodingError { throw JamError("\(name): \(describe(e))") }
    }

    public static func encode(_ session: Session) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(session)
    }

    /// The engine's view of the session's audio.
    public static func recording(_ session: Session, in package: URL) throws -> Recording {
        try Recording(tracks: session.tracks.map { t in
            (t.name, t.clips.map { (package.appending(path: $0.file), $0.position, $0.offset, $0.length) })
        })
    }

    static func describe(_ e: DecodingError) -> String {
        func path(_ ctx: DecodingError.Context) -> String {
            ctx.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        }
        switch e {
        case .keyNotFound(let k, let ctx): return "missing \(path(ctx)).\(k.stringValue)"
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx), .dataCorrupted(let ctx):
            return "\(path(ctx)): \(ctx.debugDescription)"
        @unknown default: return "\(e)"
        }
    }
}
