import Foundation

/// Makes a session from R16 project folders: finds the band, songs and their
/// names (via the helper), copies the recording into the package losslessly,
/// and writes session.json.
public enum Importer {
    public struct Options: Sendable {
        public var band: String?
        public var setup: String?
        public var name: String?
        public init(band: String? = nil, setup: String? = nil, name: String? = nil) {
            self.band = band; self.setup = setup; self.name = name
        }
    }

    public static func importRecording(_ dirs: [URL], into parent: URL, options: Options = Options(),
                                       helper: Helper = .standard,
                                       log: @escaping @Sendable (String) -> Void = { print($0) }) async throws -> URL {
        log("analyzing \(dirs.map(\.lastPathComponent).joined(separator: " + ")) ...")
        let a = try await helper.run("analyze", AnalyzeRequest(recordings: dirs.map(\.path), band: options.band,
                                                               setup: options.setup), as: Analysis.self, log: log)
        let name = options.name ?? a.sessionName
        let package = parent.appending(path: "\(name).\(SessionPackage.fileExtension)")
        if FileManager.default.fileExists(atPath: package.path) { throw JamError("\(package.path) already exists") }
        if let b = a.bandName { log("band: \(b)") } else { log("band not recognised") }

        // Copy each part to recording/ (or recording/1/, recording/2/, …).
        var copies: [String: String] = [:]   // original file → its copy, relative to the package
        do {
            for (i, part) in a.parts.enumerated() {
                let sub = a.parts.count > 1 ? "\(SessionPackage.recordingDir)/\(i + 1)" : SessionPackage.recordingDir
                let m = try await RecordingCopy.copy(URL(filePath: part.dir), to: package.appending(path: sub), log: log)
                for (orig, rel) in m { copies[orig] = "\(sub)/\(rel)" }
            }
        } catch {
            try? FileManager.default.removeItem(at: package)
            throw error
        }

        var session = Session(name: name, date: String(name.prefix(10)))
        session.band = a.band
        session.setup = a.setup
        session.sources = a.parts.map(\.dir)
        session.r16Project = a.r16Project
        session.created = Date()
        let channels = Set(a.tracks.map(\.channel)).sorted()
        for ch in channels {
            let pieces = a.tracks.filter { $0.channel == ch }
            let clips = pieces.compactMap { t -> Session.Clip? in
                guard let rel = copies[URL(filePath: t.file).resolvingSymlinksInPath().path] else { return nil }
                return Session.Clip(file: rel, position: t.partStart)
            }
            session.tracks.append(Session.Track(name: pieces.first?.name ?? "Track \(ch + 1)", channel: ch, clips: clips))
        }
        session.songs = a.songs.map { s in
            var song = Session.Song(name: s.name, start: s.start, end: s.end)
            song.nameGuessed = s.guess == "maybe"
            return song
        }
        try SessionPackage.write(session, to: package)
        log("\(session.songs.count) songs; wrote \(package.path)")
        return package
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
    public static func copy(_ source: URL, to dest: URL,
                            log: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [String: String] {
        let jobs = try plan(source)
        guard jobs.contains(where: { $0.2 || compressed.contains($0.0.pathExtension.lowercased()) }) else {
            throw JamError("\(source.path): no audio files")
        }
        log("copying \(jobs.count) files to \(dest.path) ...")
        let results = try await withThrowingTaskGroup(of: (String, String).self) { group in
            var running = 0, out: [(String, String)] = []
            for (src, rel, encode) in jobs {
                if running >= 4 { out.append(try await group.next()!); running -= 1 }
                group.addTask {
                    let fm = FileManager.default
                    let target = dest.appending(path: rel)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if encode {
                        try FLAC.encode(src, to: target)
                        guard try FLAC.samplesEqual(src, target) else { throw JamError("FLAC of \(src.path) doesn't match") }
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
