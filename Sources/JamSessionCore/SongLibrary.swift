import CryptoKit
import Foundation

/// How song names are understood (ported from musicbiz's songs.py): the
/// song a performance is of drops parenthesised parts ("(take 2)"), and the
/// band's aliases map variants to the song's name.
public struct NameRules: Sendable {
    public var aliases: [String: String]   // songKey(variant) -> name

    public init(aliases: [String: String]) {
        self.aliases = Dictionary(aliases.map { (Self.songKey($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    /// Spelling-insensitive identity: "Summer's Lie" == "summers lie".
    public static func songKey(_ name: String) -> String {
        name.lowercased().replacing(/[^0-9a-z]/, with: "")
    }

    public static func baseName(_ name: String) -> String {
        name.replacing(/\([^)]*\)/, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The song's name, or nil if it isn't a song to learn or guess ("untitled 3").
    public func canonical(_ name: String) -> String? {
        let b = Self.baseName(name)
        if b.isEmpty || b.wholeMatch(of: /(?i)untitled( \d+)?/) != nil { return nil }
        return aliases[Self.songKey(b)] ?? b
    }
}

/// A guess at which song a recording is.
public struct SongGuess: Sendable, Equatable {
    public var name: String?
    public var cost: Double
    public var margin: Double
    public var level: String        // "confident", "maybe" or "none"
}

/// A band's library of song soundprints (musicbiz's SongLibrary): one .npz
/// per known performance in bands/<band>/songs/ (its name, where it came
/// from, the session it was learned from, and its chroma), and index.tsv,
/// where a performance can be renamed or excluded ("-").
public final class SongLibrary: @unchecked Sendable {
    public let folder: URL
    public let rules: NameRules
    public let matching: BandSettings.Matching
    private var loaded: [(song: String, print: Soundprint, group: String)]?
    private let lock = NSLock()

    public init(folder: URL, rules: NameRules, matching: BandSettings.Matching = .init()) {
        self.folder = folder
        self.rules = rules
        self.matching = matching
    }

    public struct Entry: Sendable {
        public var id: String       // the file's name, without .npz
        public var stored: String   // the name it was learned under
        public var song: String     // its name in index.tsv ("-": excluded)
        public var source: String
        public var group: String
        public var url: URL
    }

    // MARK: index.tsv

    struct Row { var song: String; var source: String; var check: String }
    static let indexHeader = """
        # Every learned performance of this band's songs. Edit the "song" column to
        # rename one, or set it to - to exclude it from guessing (it stays excluded if
        # the same file is seeded again). Aliases in band.yaml still apply on top.
        # `musicbiz songs review` fills in "check" with performances that look
        # mislabelled (they sound more like another song).

        """
    var indexURL: URL { folder.appending(path: "index.tsv") }

    func readIndex() -> [String: Row] {
        guard let text = try? String(contentsOf: indexURL, encoding: .utf8) else { return [:] }
        var rows: [String: Row] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("#") || line.hasPrefix("id\t") { continue }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                + ["", "", ""]
            rows[parts[0]] = Row(song: parts[1], source: parts[2], check: parts[3])
        }
        return rows
    }

    func writeIndex(_ rows: [String: Row]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let order = rows.sorted { a, b in
            let ka = (a.value.song == "-" ? 1 : 0, a.value.song.lowercased(), a.value.source)
            let kb = (b.value.song == "-" ? 1 : 0, b.value.song.lowercased(), b.value.source)
            return ka < kb
        }
        var lines = [Self.indexHeader + "id\tsong\tsource\tcheck"]
        for (k, r) in order {
            var line = "\(k)\t\(r.song)\t\(r.source)\t\(r.check)"
            while line.hasSuffix("\t") { line.removeLast() }
            lines.append(line)
        }
        try (lines.joined(separator: "\n") + "\n").write(to: indexURL, atomically: true, encoding: .utf8)
    }

    // MARK: performances

    func url(forSource source: String) -> URL {
        let hash = Insecure.SHA1.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: String(hash.prefix(16)) + ".npz")
    }

    public func entries() -> [Entry] {
        let rows = readIndex()
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".npz") && !$0.hasPrefix(".") }.sorted()
        return files.compactMap { f in
            let url = folder.appending(path: f)
            guard let z = try? NPZ.read(url), case .string(let stored)? = z["name"] else { return nil }
            let id = String(f.dropLast(4))
            let song = rows[id].map(\.song).flatMap { $0.isEmpty ? nil : $0 } ?? stored
            func str(_ k: String) -> String { if case .string(let s)? = z[k] { s } else { "" } }
            return Entry(id: id, stored: stored, song: song, source: str("source"), group: str("group"), url: url)
        }
    }

    /// Stores a performance; false if it isn't a song or is too short.
    @discardableResult
    public func add(name: String, source: String, print: Soundprint, group: String) throws -> Bool {
        guard rules.canonical(name) != nil, print.columns >= 20 else { return false }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = url(forSource: source)
        // chroma is 12 × columns, row-major.
        var rowMajor = [Float](repeating: 0, count: 12 * print.columns)
        for c in 0..<print.columns { for p in 0..<12 { rowMajor[p * print.columns + c] = print.values[c * 12 + p] } }
        try NPZ.write([("name", .string(name)), ("source", .string(source)), ("group", .string(group)),
                       ("chroma", .floats(rowMajor, shape: [12, print.columns]))], to: url)
        var rows = readIndex()
        let id = String(url.lastPathComponent.dropLast(4))
        let excluded = rows[id]?.song == "-"
        rows[id] = Row(song: excluded ? "-" : name, source: source, check: "")
        try writeIndex(rows)
        lock.withLock { loaded = nil }
        return true
    }

    /// Forgets what was learned from one session (before learning it again).
    /// Its index.tsv rows stay, so an exclusion survives; pruneIndex() afterwards.
    @discardableResult
    public func removeGroup(_ group: String) -> Int {
        let gone = entries().filter { $0.group == group }
        for e in gone { try? FileManager.default.removeItem(at: e.url) }
        lock.withLock { loaded = nil }
        return gone.count
    }

    /// Drops index.tsv rows whose soundprint no longer exists.
    public func pruneIndex() throws {
        let rows = readIndex()
        let keep = rows.filter { FileManager.default.fileExists(atPath: folder.appending(path: "\($0.key).npz").path) }
        if keep.count != rows.count { try writeIndex(keep) }
    }

    func songOf(_ e: Entry) -> String? {
        e.song.trimmingCharacters(in: .whitespaces) == "-" ? nil : rules.canonical(e.song)
    }

    /// (song, prepared soundprint, group) for every usable performance.
    func load() -> [(song: String, print: Soundprint, group: String)] {
        if let l = lock.withLock({ loaded }) { return l }
        var out: [(song: String, print: Soundprint, group: String)] = []
        for e in entries() {
            guard let song = songOf(e), let z = try? NPZ.read(e.url),
                  case .floats(let f, let shape)? = z["chroma"], shape.count == 2, shape[0] == 12 else { continue }
            let cols = shape[1]
            var v = [Float](repeating: 0, count: f.count)
            for p in 0..<12 { for c in 0..<cols { v[c * 12 + p] = f[p * cols + c] } }
            out.append((song, Soundprint(columns: cols, values: v).prepared(), e.group))
        }
        lock.withLock { loaded = out }
        return out
    }

    /// How many performances of each song it knows.
    public func songs() -> [String: Int] {
        load().reduce(into: [:]) { $0[$1.song, default: 0] += 1 }
    }

    /// Every known song with its closest performance's cost, best first,
    /// leaving out performances learned from `excludeGroup`.
    public func ranked(_ query: Soundprint, excludeGroup: String = "") -> [(name: String, cost: Double)] {
        let lib = load()
        guard !lib.isEmpty, query.columns >= 20 else { return [] }
        let q = query.prepared()
        var best: [String: Double] = [:]
        for (song, p, group) in lib where excludeGroup.isEmpty || group != excludeGroup {
            let cost = Soundprint.dtwCost(q, p)
            if cost < best[song] ?? .infinity { best[song] = cost }
        }
        return best.map { ($0.key, $0.value) }.sorted { $0.cost < $1.cost || ($0.cost == $1.cost && $0.name < $1.name) }
    }

    public func guess(_ query: Soundprint, excludeGroup: String = "") -> SongGuess {
        guess(ranked: ranked(query, excludeGroup: excludeGroup))
    }

    public func guess(ranked: [(name: String, cost: Double)]) -> SongGuess {
        guard let first = ranked.first, first.cost.isFinite else { return SongGuess(name: nil, cost: .infinity, margin: 0, level: "none") }
        let margin = ranked.count > 1 ? ranked[1].cost - first.cost : .infinity
        let m = matching
        let level = margin >= m.confidentMargin && first.cost <= m.confidentMaxCost ? "confident"
            : margin >= m.maybeMargin && first.cost <= m.maybeMaxCost ? "maybe" : "none"
        return SongGuess(name: first.name, cost: first.cost, margin: margin, level: level)
    }
}
