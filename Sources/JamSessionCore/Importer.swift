import AVFoundation
import Foundation

/// Makes a session from R16 project folders, in steps that the import dialog
/// runs separately (describe at once; copy and analyze in the background;
/// finish when you click Import), or all at once with `importRecording`.
public enum Importer {
    public struct Options: Sendable {
        public var band: String?        // nil: recognise it; "none": no band
        public var setup: String?
        public var name: String?
        public init(band: String? = nil, setup: String? = nil, name: String? = nil) {
            self.band = band; self.setup = setup; self.name = name
        }
    }

    /// The session's default (file) name: "jacks-and-aces-2025-10-31", or
    /// just the date without a band; "-2", "-3"… if that's taken (`taken`).
    public static func sessionName(date: String, band: String?, taken: (String) -> Bool = { _ in false }) -> String {
        let base = [band, date].compactMap { $0 }.filter { !$0.isEmpty && $0 != "none" }.joined(separator: "-")
        var name = base, n = 1
        while taken(name) { n += 1; name = "\(base)-\(n)" }
        return name
    }

    /// The album's title and folder: "2025-10-31 jaxprax room mics", or just the date.
    public static func albumTitle(date: String, description: String) -> String {
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return d.isEmpty ? date : "\(date) \(d)"
    }

    /// The recording's tracks, name and date, without listening to it (fast).
    public static func describe(_ dirs: [URL]) async throws -> RecordingDescription {
        try await Analyzer.background { try Analyzer.describe(dirs) }
    }

    /// Finds the band (unless given), the songs and their names.
    /// `progress` (0…1) reports how far recognising the band has got.
    public static func analyze(_ dirs: [URL], band: String?, setup: String? = nil,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Analysis {
        try await Analyzer.background { try Analyzer.analyze(dirs, band: band, setup: setup, progress: progress) }
    }

    /// The original recording, for listening to before it's imported.
    public static func preview(_ d: RecordingDescription) throws -> Recording {
        let channels = Set(d.tracks.map(\.channel)).sorted()
        return try Recording(tracks: channels.map { ch in
            ("Track \(ch + 1)", d.tracks.filter { $0.channel == ch }.map { (URL(filePath: $0.file), $0.partStart, 0, nil) })
        })
    }

    /// Copies each part into `staging/recording` (or recording/1, recording/2, …).
    /// Returns {original file: its copy, relative to the package}.
    /// `progress(fraction)` reports how far encoding the WAVs as FLAC (and
    /// checking the FLACs) has got, each time it passes another percent.
    public static func copy(_ d: RecordingDescription, to staging: URL,
                            log: @escaping @Sendable (String) -> Void = { _ in },
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [String: String] {
        var copies: [String: String] = [:]
        // Each WAV's frames are encoded, then read again to check the FLAC.
        let frames = try d.parts.reduce(Int64(0)) { n, p in
            try n + RecordingCopy.plan(URL(filePath: p.dir)).filter(\.2).reduce(Int64(0)) { n, job in
                n + ((try? AVAudioFile(forReading: job.0).length) ?? 0)
            }
        }
        let meter = ProgressMeter(total: 2 * frames, report: progress)
        progress(0)
        for (i, part) in d.parts.enumerated() {
            let sub = d.parts.count > 1 ? "\(SessionPackage.recordingDir)/\(i + 1)" : SessionPackage.recordingDir
            let m = try await RecordingCopy.copy(URL(filePath: part.dir), to: staging.appending(path: sub), log: log,
                                                 progress: { meter.add(Int64($0)) })
            for (orig, rel) in m { copies[orig] = "\(sub)/\(rel)" }
        }
        return copies
    }

    public static func makeSession(_ a: Analysis, copies: [String: String], name: String, date: String) -> Session {
        var session = Session(name: name, date: date)
        session.band = a.band
        session.setup = a.setup
        session.sources = a.parts.map(\.dir)
        session.r16Project = a.r16Project
        session.created = Date()
        var setupPanned: [Int] = []
        for ch in Set(a.tracks.map(\.channel)).sorted() {
            let pieces = a.tracks.filter { $0.channel == ch }
            let clips = pieces.compactMap { t -> Session.Clip? in
                guard let rel = copies[URL(filePath: t.file).resolvingSymlinksInPath().path] else { return nil }
                return Session.Clip(file: rel, position: t.partStart)
            }
            var track = Session.Track(name: pieces.first?.name ?? "Track \(ch + 1)", channel: ch, clips: clips)
            track.instrument = Session.Instrument.guess(track.name)   // kept if the track's renamed
            if let pan = pieces.first?.pan { track.mix.pan = pan; setupPanned.append(session.tracks.count) }
            session.tracks.append(track)
        }
        // A stereo pair from the setup (stereo-mics' left and right): linked.
        if setupPanned.count == 2,
           session.tracks[setupPanned[0]].mix.pan == -session.tracks[setupPanned[1]].mix.pan {
            session.link(setupPanned[0], setupPanned[1])
        }
        session.songs = a.songs.map { s in
            var song = Session.Song(name: s.name, start: s.start, end: s.end)
            song.nameGuessed = s.guess == "maybe"
            return song
        }
        return session
    }

    /// Turns the staging folder into `parent/<name>.jamsession` and writes the session.
    public static func finish(staging: URL, session: Session, into parent: URL) throws -> URL {
        let package = parent.appending(path: "\(session.name).\(SessionPackage.fileExtension)")
        let fm = FileManager.default
        if fm.fileExists(atPath: package.path) { throw JamError("\(package.lastPathComponent) already exists there") }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try fm.moveItem(at: staging, to: package)
        try SessionPackage.write(session, to: package)
        return package
    }

    /// Whether a folder is on a removable or external drive (an SD card, the
    /// R16 itself over USB), where reading the recording several times over,
    /// several files at once, is slow.
    public static func isOnExternalDrive(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey])
        return v?.volumeIsInternal == false || v?.volumeIsRemovable == true || v?.volumeIsEjectable == true
    }

    /// Copies folders as they are (one file at a time, in large reads: the
    /// fastest way off a card) into `local/1/<name>`, `local/2/<name>`, ….
    /// `progress(bytes done, bytes in all)` is called as it goes; it stops
    /// when the task it's run in is cancelled. Returns the copies.
    public static func copyFolders(_ dirs: [URL], to local: URL,
                                   progress: (Int64, Int64) -> Void) throws -> [URL] {
        do {
            let fm = FileManager.default
            var jobs: [(URL, URL, Int64)] = [], out: [URL] = []
            for (i, dir) in dirs.enumerated() {
                let copy = local.appending(path: "\(i + 1)/\(dir.lastPathComponent)")
                out.append(copy)
                let base = dir.resolvingSymlinksInPath().path
                guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { continue }
                for case let f as URL in e {
                    let v = try f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard v.isRegularFile == true else { continue }
                    let rel = String(f.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
                    jobs.append((f, copy.appending(path: rel), Int64(v.fileSize ?? 0)))
                }
            }
            let total = jobs.reduce(0) { $0 + $1.2 }
            var done: Int64 = 0
            progress(0, total)
            for (src, dst, _) in jobs {
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard fm.createFile(atPath: dst.path, contents: nil) else { throw JamError("can't write \(dst.path)") }
                let input = try FileHandle(forReadingFrom: src), output = try FileHandle(forWritingTo: dst)
                defer { try? input.close(); try? output.close() }
                while true {
                    try Task.checkCancellation()
                    let data = try input.read(upToCount: 8 << 20) ?? Data()
                    if data.isEmpty { break }
                    try output.write(contentsOf: data)
                    done += Int64(data.count)
                    progress(done, total)
                }
            }
            return out
        }
    }

    /// A staging folder for copying into, next to where the session will go.
    public static func stagingFolder(in parent: URL) throws -> URL {
        let url = parent.appending(path: ".importing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// All the steps at once (jamprobe import).
    public static func importRecording(_ dirs: [URL], into parent: URL, options: Options = Options(),
                                       log: @escaping @Sendable (String) -> Void = { print($0) }) async throws -> URL {
        log("analyzing \(dirs.map(\.lastPathComponent).joined(separator: " + ")) ...")
        let a = try await analyze(dirs, band: options.band, setup: options.setup)
        if let b = a.bandName { log("band: \(b)") } else { log("band not recognised") }
        let name = options.name ?? sessionName(date: a.date, band: a.band)
        if FileManager.default.fileExists(atPath: parent.appending(path: "\(name).\(SessionPackage.fileExtension)").path) {
            throw JamError("\(name).\(SessionPackage.fileExtension) already exists")
        }
        let staging = try stagingFolder(in: parent)
        do {
            let copies = try await copy(a.description, to: staging, log: log)
            let package = try finish(staging: staging, session: makeSession(a, copies: copies, name: name, date: a.date),
                                     into: parent)
            log("\(a.songs.count) songs; wrote \(package.path)")
            return package
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }
}

/// A lossless copy of an R16 project folder: WAVs become verified FLACs, other
/// audio (already compressed) and the R16's own files are copied as they are.
public enum RecordingCopy {
    static let compressed: Set<String> = ["m4a", "mp4", "aac", "mp3", "flac", "ogg", "opus", "aif", "aiff", "caf"]

    /// What to copy: (source, destination relative to the copy, encode as FLAC).
    static func plan(_ source: URL) throws -> [(URL, String, Bool)] {
        let root = source.resolvingSymlinksInPath()
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles])
        else { throw JamError("can't read \(root.path)") }
        var jobs: [(URL, String, Bool)] = []
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  url.pathExtension.lowercased() != "reapeaks" else { continue }
            let rel = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
            let inAudio = url.deletingLastPathComponent().lastPathComponent.uppercased() == "AUDIO"
            if inAudio && url.pathExtension.lowercased() == "wav" {
                jobs.append((url, String(rel.dropLast(4)) + ".flac", true))
            } else {
                jobs.append((url, rel, false))
            }
        }
        return jobs
    }

    /// Returns {original file path: path of its copy relative to `dest`}.
    /// `progress` gets the frames of each chunk of WAV encoded, then of each checked.
    public static func copy(_ source: URL, to dest: URL,
                            log: @escaping @Sendable (String) -> Void = { _ in },
                            progress: @escaping @Sendable (AVAudioFrameCount) -> Void = { _ in }) async throws -> [String: String] {
        let jobs = try plan(source)
        guard jobs.contains(where: { $0.2 || compressed.contains($0.0.pathExtension.lowercased()) }) else {
            throw JamError("\(source.path): no audio files")
        }
        log("copying \(jobs.count) files to \(dest.path) ...")
        let results = try await withThrowingTaskGroup(of: (String, String).self) { group in
            var running = 0, out: [(String, String)] = []
            for (src, rel, encode) in jobs {
                try Task.checkCancellation()
                if running >= 4 { out.append(try await group.next()!); running -= 1 }
                group.addTask {
                    let fm = FileManager.default
                    let target = dest.appending(path: rel)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if encode {
                        try FLAC.encode(src, to: target, progress: progress)
                        guard try FLAC.samplesEqual(src, target, progress: progress) else {
                            throw JamError("FLAC of \(src.path) doesn't match")
                        }
                    } else {
                        try? fm.removeItem(at: target)
                        try fm.copyItem(at: src, to: target)
                        guard fm.contentsEqual(atPath: src.path, andPath: target.path) else {
                            throw JamError("copy of \(src.path) doesn't match")
                        }
                    }
                    log("  \(rel)")
                    return (src.resolvingSymlinksInPath().path, rel)
                }
                running += 1
            }
            for try await r in group { out.append(r) }
            return out
        }
        return Dictionary(results, uniquingKeysWith: { a, _ in a })
    }
}

/// Adds up work done from several threads, reporting the fraction done
/// each time it passes another percent.
final class ProgressMeter: @unchecked Sendable {
    private let total: Int64
    private let report: @Sendable (Double) -> Void
    private var done: Int64 = 0, percent = 0
    private let lock = NSLock()
    init(total: Int64, report: @escaping @Sendable (Double) -> Void) { self.total = max(1, total); self.report = report }
    func add(_ n: Int64) {
        let f: Double? = lock.withLock {
            done += n
            let p = Int(min(100, done * 100 / total))
            guard p > percent else { return nil }
            percent = p
            return Double(done) / Double(total)
        }
        if let f { report(min(1, f)) }
    }
}
