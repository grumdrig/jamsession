import AVFoundation
import Foundation

/// Exporting a session's shared songs as tagged MP3s into a folder: a
/// snowmound.com album folder (with album.json), or any folder.
///
/// Each MP3 carries its song's ID as its soundmound_id tag (the site keys
/// plays, votes and comments by it) and the session as jamsession_session.
/// Publishing again replaces this session's MP3s in the folder: those tagged
/// with the session (or with musicbiz_session, from before Jam Session) or
/// with one of its songs' IDs go to the Trash. Other sessions' MP3s in a
/// shared folder are left alone.
public enum Publisher {
    public static let sessionTag = "jamsession_session"
    public static let musicbizTag = "musicbiz_session"

    public enum Target: Sendable, Equatable {
        case album(URL)     // a snowmound.com album folder: album.json is kept up to date
        case folder(URL)    // just the MP3s
        public var url: URL { switch self { case .album(let u), .folder(let u): u } }
    }

    public struct Item: Sendable, Identifiable {
        public var id: String { songID }
        public var songID: String
        public var songIndex: Int
        public var number: String       // "08", or "2-08" on disc 2
        public var title: String        // the song's name (repeats aren't numbered: the filename has the song's number)
        public var filename: String
        /// The ID it's published with: the song's, or one it takes over from an
        /// MP3 musicbiz published (so it keeps that song's plays and votes).
        public var siteID: String
        public var replaces: String?    // a file of this session's it replaces
    }

    public struct Plan: Sendable {
        public var target: Target
        public var sessionKey: String   // "band/session", tagged on the MP3s
        public var artist: String
        public var album: String
        public var items: [Item]
        public var trash: [URL]         // this session's MP3s now in the folder (or in earlier album folders)
        public var earlierFolders: [URL] = []   // album folders it moves out of (a changed title)
        public var others: [String: String]   // other sessions' MP3s: filename -> session
        public var warnings: [String]
        public var adopted: [String: String] { // song ID -> the ID it takes over
            Dictionary(uniqueKeysWithValues: items.filter { $0.siteID != $0.songID }.map { ($0.songID, $0.siteID) })
        }
    }

    /// Titles with repeats numbered, as musicbiz published them (to find its MP3s):
    /// ["FAFO", "Red", "fafo"] -> ["FAFO (take 1)", "Red", "fafo (take 2)"].
    public static func musicbizTitles(_ names: [String]) -> [String] {
        let key = { (n: String) in n.lowercased().split(separator: " ").joined(separator: " ") }
        var counts: [String: Int] = [:]
        for n in names { counts[key(n), default: 0] += 1 }
        var seen: [String: Int] = [:]
        return names.map { n in
            let k = key(n)
            guard counts[k]! > 1 else { return n }
            seen[k, default: 0] += 1
            return "\(n.trimmingCharacters(in: .whitespaces)) (take \(seen[k]!))"
        }
    }

    public static func safeFilename(_ name: String) -> String {
        let s = name.replacing(/[\/\\:*?"<>|]+/, with: "_").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "untitled" : s
    }

    /// An album folder's name: the title without the characters folders can't
    /// have (or that the site would trip on).
    public static func folderName(_ title: String) -> String {
        let s = title.replacing(/[\/\\:*?"<>|]+/, with: "").replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "untitled" : s
    }

    /// The folder in a band's publish folder that a session's album goes to: named for its title.
    public static func albumFolder(_ session: Session, in root: URL) -> URL {
        root.appending(path: folderName(session.albumTitle), directoryHint: .isDirectory)
    }

    /// Album folders the session was published to before (under another
    /// title), next to `folder`: its album moves out of them.
    static func earlierFolders(_ session: Session, besides folder: URL) -> [URL] {
        let root = folder.deletingLastPathComponent().standardizedFileURL
        var names = Set(session.songs.compactMap { $0.published.map { URL(filePath: $0.path).deletingLastPathComponent() } }
            .filter { $0.deletingLastPathComponent().standardizedFileURL.path == root.path }
            .map(\.lastPathComponent))
        if let d = session.destination, !d.isEmpty { names.insert(d) }
        names.remove(folder.lastPathComponent)
        return names.sorted().map { root.appending(path: $0, directoryHint: .isDirectory) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Works out what publishing would do, changing nothing.
    public static func plan(_ session: Session, artist: String, target: Target) throws -> Plan {
        let key = "\(session.band ?? "none")/\(session.name)"
        let folder = target.url
        let fm = FileManager.default
        let ids = Set(session.songs.map(\.id))
        var mine: [(URL, [String: String])] = [], others: [String: String] = [:], untagged: [String] = []
        func mp3s(_ folder: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "mp3" && !$0.lastPathComponent.hasPrefix(".") }
        }
        func isMine(_ t: [String: String]) -> Bool {
            (t[sessionTag] ?? t[musicbizTag]) == key || t["soundmound_id"].map(ids.contains) == true
        }
        for f in mp3s(folder) {
            let t = MP3.tags(f)
            let session = t[sessionTag] ?? t[musicbizTag]
            if isMine(t) { mine.append((f, t)) }
            else if let session { others[f.lastPathComponent] = session }
            else if let id = t["soundmound_id"], !id.isEmpty { others[f.lastPathComponent] = "id:\(id)" }
            else { untagged.append(f.lastPathComponent) }
        }
        // A changed title: this session's MP3s in the folders it was published to before move here.
        var earlier: [URL] = []
        if case .album = target {
            for old in earlierFolders(session, besides: folder) {
                let moving = mp3s(old).map { ($0, MP3.tags($0)) }.filter { isMine($0.1) }
                if !moving.isEmpty { earlier.append(old); mine += moving }
            }
        }
        if case .album = target, !untagged.isEmpty {
            throw JamError("\(folder.path) has MP3s that don't say which session they're from, so publishing "
                           + "can't tell whether to replace them: \(untagged.sorted().joined(separator: ", ")). "
                           + "Move them away first.")
        }

        let shared = session.songs.indices.filter { session.songs[$0].share }
        let names = shared.map { session.songs[$0].name.trimmingCharacters(in: .whitespaces) }
        let musicbizNames = musicbizTitles(shared.map { session.songs[$0].name })
        var items: [Item] = [], used = Set(others.keys), warnings: [String] = []
        // MP3s musicbiz published for this session, by title, for their IDs.
        var legacy: [String: URL] = [:]
        for (f, t) in mine where t[sessionTag] == nil && t["soundmound_id"] == nil {
            if let title = t["TIT2"] { legacy[title] = f }
        }
        for (k, i) in shared.enumerated() {
            let song = session.songs[i]
            let n = String(format: "%02d", i + 1)
            let number = session.disc.map { "\($0)-\(n)" } ?? n
            var filename = "\(number) \(safeFilename(names[k])).mp3"
            if used.contains(filename) { filename = "\(number) \(safeFilename(names[k])) (\(safeFilename(session.name))).mp3" }
            if used.contains(filename) { throw JamError("\(folder.path) already has \(filename) from another session") }
            used.insert(filename)
            var siteID = song.id
            if song.published == nil, let old = legacy.removeValue(forKey: musicbizNames[k]), let id = try? MP3.siteID(old) {
                siteID = id
            }
            let replaces = mine.first { $0.1["soundmound_id"] == siteID }?.0.lastPathComponent
                ?? (siteID != song.id ? mine.first { MP3.siteIDMatches($0.0, siteID) }?.0.lastPathComponent : nil)
            items.append(Item(songID: song.id, songIndex: i, number: number, title: names[k], filename: filename,
                              siteID: siteID, replaces: replaces))
            if song.nameGuessed { warnings.append("“\(song.name)” is a guessed name; confirm it or rename it") }
            if song.name.hasPrefix("untitled") { warnings.append("“\(song.name)” hasn't been named") }
        }
        return Plan(target: target, sessionKey: key, artist: artist, album: session.albumTitle, items: items,
                    trash: mine.map(\.0), earlierFolders: earlier, others: others, warnings: warnings)
    }

    public struct Progress: Sendable {
        public var done: Int
        public var total: Int
        public var message: String
    }

    /// Renders and encodes every song, then swaps them into the folder (this
    /// session's old MP3s to the Trash) and updates album.json. Returns each
    /// song's published file.
    public static func run(_ plan: Plan, session: Session, package: URL,
                           trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                           progress: @escaping @Sendable (Progress) -> Void) throws -> [String: URL] {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "jamsession-publish-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let recording = try SessionPackage.recording(session, in: package)
        let mixPlan = session.mixPlan(duration: recording.duration)
        let total = session.songs.count
        // Several songs at once: each render has its own engine.
        final class State: @unchecked Sendable {
            let lock = NSLock()
            var made: [URL?]
            var done = 0
            var error: Error?
            init(_ n: Int) { made = Array(repeating: nil, count: n) }
        }
        let state = State(plan.items.count)
        let items = plan.items, tracks = session.tracks.map(\.mix), master = session.master
        let songs = session.songs, disc = session.disc, date = session.date
        let lanes = max(1, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
        progress(Progress(done: 0, total: items.count, message: "Rendering \(items.count) songs"))
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            for k in stride(from: lane, to: items.count, by: lanes) {
                if state.lock.withLock({ state.error != nil }) { return }
                let item = items[k], song = songs[item.songIndex]
                let wav = work.appending(path: "\(k).wav"), mp3 = work.appending(path: "\(k).mp3")
                do {
                    _ = try OfflineRenderer.render(recording, mixes: tracks, master: master, plan: mixPlan,
                                                   from: song.start, to: song.end,
                                                   fadeIn: song.fadeIn, fadeOut: song.fadeOut, output: wav)
                    var tags = [("title", item.title), ("artist", plan.artist), ("album", plan.album),
                                ("track", "\(item.songIndex + 1)/\(total)"),
                                ("soundmound_id", item.siteID), (sessionTag, plan.sessionKey)]
                    if let disc { tags.append(("disc", String(disc))) }
                    if date.count == 10 { tags.append(("date", date)) }
                    var gain: Double?
                    if master.normalizeLoudness {
                        let lufs = try LUFS.integrated(wav)
                        if lufs.isFinite { gain = Double(master.loudnessLUFS) - lufs }
                    }
                    try MP3.encode(wav, to: mp3, tags: tags, gainDB: gain)
                    try? FileManager.default.removeItem(at: wav)
                    let n = state.lock.withLock { state.made[k] = mp3; state.done += 1; return state.done }
                    let adjusted = gain.map { String(format: " (%+.1f dB)", $0) } ?? ""
                    progress(Progress(done: n, total: items.count, message: "Made \(item.number) \(item.title)\(adjusted)"))
                } catch {
                    state.lock.withLock { if state.error == nil { state.error = error } }
                    return
                }
            }
        }
        if let error = state.error { throw error }
        let made = zip(items, state.made).map { ($0, $1!) }

        progress(Progress(done: plan.items.count, total: plan.items.count, message: "Moving into place"))
        let folder = plan.target.url
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for f in plan.trash where fm.fileExists(atPath: f.path) { try trash(f) }
        var out: [String: URL] = [:]
        for (item, mp3) in made {
            let dest = folder.appending(path: item.filename)
            if fm.fileExists(atPath: dest.path) { try trash(dest) }
            try fm.moveItem(at: mp3, to: dest)
            // readable by the web server (an exFAT drive makes files rwx------)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dest.path)
            out[item.songID] = dest
        }
        if case .album = plan.target {
            var files = plan.others.filter { !$0.value.hasPrefix("id:") }
            for item in plan.items { files[item.filename] = plan.sessionKey }
            let existing = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            let config = Album.update(try Album.read(folder), files: files, title: session.albumTitle,
                                      existing: existing, date: session.date.count == 10 ? session.date : nil,
                                      folder: folder.lastPathComponent, notes: session.notes)
            try Album.write(config, to: folder)
        }
        // Folders the album moved out of: gone, if nothing else is left in them.
        for old in plan.earlierFolders {
            let left = ((try? fm.contentsOfDirectory(atPath: old.path)) ?? [])
                .filter { !$0.hasPrefix(".") && $0 != Album.file }
            if left.isEmpty { try trash(old) }
        }
        return out
    }
}

extension MP3 {
    static func siteIDMatches(_ url: URL, _ id: String) -> Bool { (try? siteID(url)) == id }
}

extension Session {
    /// The songs to add to the band's song library: fingerprinted, with a
    /// confirmed name (not a guess, not "untitled").
    public var songsToLearn: [Song] {
        songs.filter { $0.fingerprint && !$0.nameGuessed && !$0.name.hasPrefix("untitled") }
    }

    /// The helper's request to learn this session's songs into the band's
    /// library (replacing what it learned from this session before).
    public func learnRequest(package: URL) throws -> LearnRequest? {
        guard let band, !songsToLearn.isEmpty else { return nil }
        return LearnRequest(band: band, setup: setup, group: libraryGroup, tracks: try audioPieces(package: package),
                            songs: songsToLearn.map { LearnRequest.Song(name: $0.name, start: $0.start, end: $0.end) })
    }
}

extension Session {
    /// What the song library files this session's songs under.
    public var libraryGroup: String { "session:\(band ?? "none")/\(name)" }

    /// Each track's audio files and where they sit, for the helper.
    public func audioPieces(package: URL) throws -> [[LearnRequest.Piece]] {
        try tracks.map { t in
            try t.clips.map { c -> LearnRequest.Piece in
                let url = package.appending(path: c.file)
                let f = try AVAudioFile(forReading: url)
                let length = c.length ?? (Double(f.length) / f.fileFormat.sampleRate - c.offset)
                return LearnRequest.Piece(path: url.path, position: c.position, length: length, offset: c.offset)
            }
        }
    }

    /// The helper's request to find which known songs song i sounds like.
    public func identifyRequest(song i: Int, package: URL) throws -> IdentifyRequest? {
        guard let band else { return nil }
        return IdentifyRequest(band: band, setup: setup, tracks: try audioPieces(package: package),
                               start: songs[i].start, end: songs[i].end, excludeGroup: libraryGroup)
    }
}
