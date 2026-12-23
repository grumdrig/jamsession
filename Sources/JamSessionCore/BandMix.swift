import Foundation

/// A band's (or recording setup's) default mix, given to its new sessions:
/// each track's name, instrument and effects (matched to a session's tracks
/// by R16 channel, else by name), the track order, and the master. Saved as
/// `mix.json` in the band's library folder (`bands/<band>/`, or
/// `setups/<setup>/`); until there is one, it's read from the band's REAPER
/// `template.RPP` (levels, pans, mutes and the ambience/reverb sends).
public struct BandMix: Codable, Sendable, Equatable {
    public struct Track: Codable, Sendable, Equatable {
        public var channel: Int?
        public var name: String
        public var instrument: Session.Instrument?
        public var mix: TrackMix
        public var link: Int? = nil     // the other half of its stereo pair (an index in tracks)
    }

    /// 2: a stereo pair's level and balance are its upper track's level and pan.
    public var format = 2
    public var tracks: [Track] = []
    public var master = MasterMix()
    public var saved: Date?

    public enum Source: Sendable, Equatable {
        case saved(URL)       // mix.json
        case reaper(URL)      // converted from template.RPP
        public var url: URL { switch self { case .saved(let u), .reaper(let u): u } }
        public var isSaved: Bool { if case .saved = self { true } else { false } }
    }

    public static let fileName = "mix.json"

    /// Where a band's (else a setup's) mix lives, or would be saved.
    public static func folder(band: String?, setup: String?, library: URL = Library.standardURL) -> URL? {
        if let band { return library.appending(path: "bands/\(band)") }
        if let setup { return library.appending(path: "setups/\(setup)") }
        return nil
    }

    /// The band's (else the setup's) default mix, if it has one.
    public static func load(band: String?, setup: String?, library: URL = Library.standardURL) throws -> (BandMix, Source)? {
        let folders = [band.map { library.appending(path: "bands/\($0)") },
                       setup.map { library.appending(path: "setups/\($0)") }].compactMap { $0 }
        for folder in folders {
            let json = folder.appending(path: fileName)
            if FileManager.default.fileExists(atPath: json.path) {
                let d = JSONDecoder()
                d.dateDecodingStrategy = .iso8601
                return (try d.decode(BandMix.self, from: Data(contentsOf: json)), .saved(json))
            }
            let rpp = folder.appending(path: "template.RPP")
            if let text = try? String(contentsOf: rpp, encoding: .utf8) {
                return (fromReaper(text), .reaper(rpp))
            }
        }
        return nil
    }

    /// Writes mix.json into `folder` (which must exist: it's the band's).
    public func save(in folder: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            throw JamError("there's no folder for it in the library (\(folder.path))")
        }
        var m = self
        m.saved = Date()
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        let url = folder.appending(path: Self.fileName)
        try e.encode(m).write(to: url, options: .atomic)
        return url
    }

    /// What a REAPER template says: each track's VOLPAN (linear volume and
    /// pan) and mute, and the sends into tracks named ambiance/ambience and
    /// reverb (AUXRECV source index, linear volume). Its plugins (ReaComp,
    /// ReaEQ…) can't be read, so EQ and compression stay flat.
    public static func fromReaper(_ text: String) -> BandMix {
        struct T { var name = ""; var vol: Double = 1; var pan: Double = 0; var mute = false; var recv: [(Int, Double)] = [] }
        var tracks: [T] = []
        var depth = 0, trackDepth: Int?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("<") {
                depth += 1
                if line.hasPrefix("<TRACK") { tracks.append(T()); trackDepth = depth }
                continue
            }
            if line == ">" {
                if depth == trackDepth { trackDepth = nil }
                depth -= 1
                continue
            }
            guard trackDepth == depth, !tracks.isEmpty else { continue }   // only the track's own lines
            let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let key = f.first else { continue }
            switch key {
            case "NAME":
                var name = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("\"") && name.hasSuffix("\"") && name.count >= 2 { name = String(name.dropFirst().dropLast()) }
                tracks[tracks.count - 1].name = name
            case "VOLPAN" where f.count >= 3:
                tracks[tracks.count - 1].vol = Double(f[1]) ?? 1
                tracks[tracks.count - 1].pan = Double(f[2]) ?? 0
            case "MUTESOLO" where f.count >= 2:
                tracks[tracks.count - 1].mute = f[1] == "1"
            case "AUXRECV" where f.count >= 4:
                if let src = Int(f[1]), let vol = Double(f[3]) { tracks[tracks.count - 1].recv.append((src, vol)) }
            default: break
            }
        }
        func isSend(_ name: String) -> String? {
            switch name.lowercased() {
            case "ambiance", "ambience", "room": "ambience"
            case "reverb", "hall": "reverb"
            default: nil
            }
        }
        var mix = BandMix()
        var sends: [Int: (ambience: Double, reverb: Double)] = [:]
        for t in tracks {
            guard let kind = isSend(t.name) else { continue }
            for (src, vol) in t.recv {
                var s = sends[src] ?? (0, 0)
                if kind == "ambience" { s.ambience = vol } else { s.reverb = vol }
                sends[src] = s
            }
        }
        for (i, t) in tracks.enumerated() where isSend(t.name) == nil {
            var m = TrackMix()
            m.gainDB = t.vol > 0 ? max(-36, min(12, Float(20 * log10(t.vol)))) : -36
            m.pan = Float(max(-1, min(1, t.pan)))
            m.mute = t.mute
            m.ambience = Float(min(1, sends[i]?.ambience ?? 0))
            m.reverb = Float(min(1, sends[i]?.reverb ?? 0))
            mix.tracks.append(Track(channel: nil, name: t.name, instrument: nil, mix: m))
        }
        return mix
    }
}

extension Session {
    /// The session's mix as a band default: its tracks in their order, and the master.
    public var bandMix: BandMix {
        var m = BandMix()
        m.tracks = tracks.indices.map { i in
            let t = tracks[i]
            return BandMix.Track(channel: t.channel, name: t.name, instrument: t.instrument, mix: t.mix, link: partner(i))
        }
        m.master = master
        return m
    }

    /// Gives the tracks the band's mix: each track that matches one of the
    /// band's (by channel, else by name) gets its effects and instrument, and
    /// the tracks are put in the band's order (unmatched ones after), and
    /// stereo pairs linked. Names stay as they are. Returns how many tracks matched.
    @discardableResult
    public mutating func apply(_ band: BandMix) -> Int {
        var order: [Int: Int] = [:]   // session track index -> place in the band's order
        var used = Set<Int>()
        var matched: [Int: String] = [:]   // the band's track index -> session track ID
        for (k, bt) in band.tracks.enumerated() {
            let i = tracks.indices.first { i in !used.contains(i) && bt.channel != nil && tracks[i].channel == bt.channel }
                ?? tracks.indices.first { i in !used.contains(i) && tracks[i].name.lowercased() == bt.name.lowercased() }
            guard let i else { continue }
            used.insert(i)
            order[i] = k
            matched[k] = tracks[i].id
            tracks[i].mix = bt.mix
            if let inst = bt.instrument { tracks[i].instrument = inst }
        }
        let indexed = tracks.enumerated().map { (i, t) in (order[i] ?? band.tracks.count + i, t) }
        tracks = indexed.sorted { $0.0 < $1.0 }.map(\.1)
        for (k, bt) in band.tracks.enumerated() {
            guard let l = bt.link, let a = matched[k], let b = matched[l],
                  let i = tracks.firstIndex(where: { $0.id == a }), let j = tracks.firstIndex(where: { $0.id == b }),
                  partner(i) != j else { continue }
            unlink(i); unlink(j)
            tracks[i].link = b; tracks[j].link = a
            // Next to each other, the upper first; then one level and balance.
            let (upper, lower) = (min(i, j), max(i, j))
            if lower != upper + 1 { let t = tracks.remove(at: lower); tracks.insert(t, at: upper + 1) }
            pairUp(upper, upper + 1, mixesPaired: band.format >= 2)
        }
        master = band.master
        return used.count
    }
}
