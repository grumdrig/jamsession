import Foundation
import Yams

/// A band's settings from the library (ported from musicbiz's config.py):
/// the defaults below (musicbiz's config.yaml), merged key by key with
/// `bands/<band>/band.yaml`, and with `setups/<setup>/setup.yaml` when the
/// recording was made with a setup (which replaces the channels and can
/// override detection; the band keeps its name).
public struct BandSettings: Sendable {
    public struct Channel: Sendable, Equatable {
        public var channel: Int
        public var name: String
        public var roles: [String]
        public var pan: Float? = nil     // -1 (left) ... 1 (right), for a setup's tracks
    }

    /// Thresholds for trusting a song library guess (see SongLibrary.guess).
    public struct Matching: Sendable, Equatable {
        public var confidentMargin = 0.012
        public var confidentMaxCost = 0.11
        public var maybeMargin = 0.005
        public var maybeMaxCost = 0.13
        public init() {}
    }

    public var band: String              // its folder under bands/; "" for none
    public var setup: String?
    public var name: String
    public var publishDir: String?
    public var channels: [Channel]
    public var detection: DetectParams
    public var detectionRoles: [String]
    public var aliases: [String: String]  // as written in band.yaml: variant -> song name
    public var matching: Matching
    public var library: URL

    public var bandFolder: URL { library.appending(path: "bands/\(band)") }
    public var songsFolder: URL { bandFolder.appending(path: "songs") }

    /// musicbiz's config.yaml, the base every band.yaml is merged over.
    nonisolated(unsafe) static let defaults: [String: Any] = [
        "detection": [
            "roles": ["drums", "bass"],
            "window_s": 0.5, "playing_percentile": 75, "active_db": 12.0, "smooth_s": 4.0,
            "min_active_fraction": 0.5, "merge_gap_s": 8.0, "min_song_s": 45.0,
            "pad_before_s": 2.0, "pad_after_s": 3.0,
            "extend_db": 14.0, "extend_window_s": 4.0, "extend_density": 0.8, "extend_max_s": 60.0,
        ] as [String: Any],
        "songs": ["matching": ["confident_margin": 0.012, "confident_max_cost": 0.11,
                               "maybe_margin": 0.005, "maybe_max_cost": 0.13] as [String: Any]] as [String: Any],
    ]

    /// Settings with no band: detection uses every track; no song library.
    /// No band's settings: the defaults (with the setup's tracks, if given).
    public static func none(setup: String? = nil, library: URL = Library.standardURL) throws -> BandSettings {
        let (raw, setupID) = try withSetup(defaults, setup, library: library)
        return try BandSettings(band: "", raw: raw, setup: setupID, library: library)
    }

    /// The band's settings (with the setup's tracks, if given).
    public static func load(band: String, setup: String? = nil, library: URL = Library.standardURL) throws -> BandSettings {
        let id = slugify(band)
        let file = library.appending(path: "bands/\(id)/band.yaml")
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw JamError("unknown band \(id) (known: \(listBands(library: library).joined(separator: ", ")))")
        }
        let (raw, setupID) = try withSetup(deepMerge(defaults, try readYAML(file)), setup, library: library)
        return try BandSettings(band: id, raw: raw, setup: setupID, library: library)
    }

    /// The settings with the setup's merged over them (but not its name).
    static func withSetup(_ raw: [String: Any], _ setup: String?, library: URL) throws -> ([String: Any], String?) {
        guard let setup else { return (raw, nil) }
        let s = slugify(setup)
        let sfile = library.appending(path: "setups/\(s)/setup.yaml")
        guard FileManager.default.fileExists(atPath: sfile.path) else { throw JamError("unknown setup \(s)") }
        var over = try readYAML(sfile)
        over.removeValue(forKey: "name")
        return (deepMerge(raw, over), s)
    }

    init(band: String, raw: [String: Any], setup: String?, library: URL) throws {
        self.band = band
        self.setup = setup
        self.library = library
        name = (raw["name"].map { "\($0)" }) ?? band
        publishDir = (raw["publish_dir"] as? String).map { NSString(string: $0).expandingTildeInPath }
        channels = ((raw["channels"] as? [[String: Any]]) ?? []).compactMap { c in
            guard let ch = Self.int(c["channel"]), let name = c["name"] else { return nil }
            let pan = (c["pan"] as? Double).map(Float.init) ?? Self.int(c["pan"]).map(Float.init)
            return Channel(channel: ch, name: "\(name)", roles: (c["roles"] as? [Any])?.map { "\($0)" } ?? [],
                           pan: pan.map { max(-1, min(1, $0)) })
        }.sorted { $0.channel < $1.channel }
        var det = (raw["detection"] as? [String: Any]) ?? [:]
        detectionRoles = (det.removeValue(forKey: "roles") as? [Any])?.map { "\($0)" } ?? []
        detection = try DetectParams(det)
        let songs = (raw["songs"] as? [String: Any]) ?? [:]
        aliases = ((songs["aliases"] as? [String: Any]) ?? [:]).reduce(into: [:]) { $0["\($1.key)"] = "\($1.value)" }
        let m = (songs["matching"] as? [String: Any]) ?? [:]
        var matching = Matching()
        if let v = Self.double(m["confident_margin"]) { matching.confidentMargin = v }
        if let v = Self.double(m["confident_max_cost"]) { matching.confidentMaxCost = v }
        if let v = Self.double(m["maybe_margin"]) { matching.maybeMargin = v }
        if let v = Self.double(m["maybe_max_cost"]) { matching.maybeMaxCost = v }
        self.matching = matching
    }

    /// The band's song library.
    public var songLibrary: SongLibrary {
        SongLibrary(folder: songsFolder, rules: NameRules(aliases: aliases), matching: matching)
    }

    // MARK: the library's bands and setups

    public static func listBands(library: URL = Library.standardURL) -> [String] {
        list(library.appending(path: "bands"), "band.yaml")
    }

    public static func listSetups(library: URL = Library.standardURL) -> [String] {
        list(library.appending(path: "setups"), "setup.yaml")
    }

    static func list(_ dir: URL, _ file: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && FileManager.default.fileExists(atPath: dir.appending(path: "\($0)/\(file)").path) }
            .sorted()
    }

    /// The first setup whose `use_when` fits the recording (its R16 track
    /// numbers, 1-16), e.g. `track_count: 2`.
    public static func chooseSetup(tracks: [Int], requested: String?, library: URL = Library.standardURL) -> String? {
        if let requested { return requested.lowercased() == "none" ? nil : requested }
        for name in listSetups(library: library) {
            guard let raw = try? readYAML(library.appending(path: "setups/\(name)/setup.yaml")),
                  let rule = raw["use_when"] as? [String: Any] else { continue }
            if let n = int(rule["track_count"]), n != tracks.count { continue }
            if let t = rule["tracks"] as? [Any], t.compactMap(int).sorted() != tracks.sorted() { continue }
            return name
        }
        return nil
    }

    /// The settings with their channels renumbered, in order, onto the
    /// recording's when none of them were recorded but as many tracks were:
    /// stereo-mics' channels 0-1 are usually R16 tracks 7-8 (channels 6-7).
    public func fitted(to recorded: [Int]) -> BandSettings {
        let recorded = recorded.sorted()
        guard !channels.isEmpty, channels.count == recorded.count,
              Set(channels.map(\.channel)).isDisjoint(with: recorded) else { return self }
        var s = self
        for (i, ch) in recorded.enumerated() { s.channels[i].channel = ch }
        return s
    }

    // MARK: helpers

    public static func slugify(_ s: String) -> String {
        s.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    static func readYAML(_ url: URL) throws -> [String: Any] {
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let loaded = try Yams.load(yaml: text) else { return [:] }
        guard let dict = loaded as? [String: Any] else { throw JamError("\(url.path): expected a mapping at top level") }
        return dict
    }

    static func deepMerge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in over {
            if let vd = v as? [String: Any], let bd = out[k] as? [String: Any] { out[k] = deepMerge(bd, vd) } else { out[k] = v }
        }
        return out
    }

    static func double(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: d
        case let i as Int: Double(i)
        case let s as String: Double(s)
        default: nil
        }
    }

    static func int(_ v: Any?) -> Int? {
        switch v {
        case let i as Int: i
        case let d as Double where d == d.rounded(): Int(d)
        case let s as String: Int(s)
        default: nil
        }
    }
}
