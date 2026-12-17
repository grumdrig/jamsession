import AVFoundation
import Foundation

/// A Zoom R16 project folder (ported from musicbiz's r16.py): its name and
/// track table from PRJDATA.ZDT, and its MONO-NNN audio files by channel
/// (R16 track − 1).
public struct R16Project: Sendable {
    public var root: URL
    public var name: String
    public var trackFiles: [Int: String]    // R16 track (1-16) -> "MONO-006.WAV"
    public var files: [Int: URL]            // channel -> its file
    public var durations: [Int: Double]     // channel -> seconds
    public var recorded: Date

    public var duration: Double { durations.values.max() ?? 0 }

    static let compressed: Set<String> = ["m4a", "mp4", "aac", "mp3", "flac", "ogg", "opus", "aif", "aiff", "caf"]

    /// The project file's name and track table (track -> file; empty tracks absent).
    public static func readProjectFile(_ url: URL) throws -> (String, [Int: String]) {
        let d = try Data(contentsOf: url)
        guard d.starts(with: Data("ZOOM R-16".utf8)) else { throw JamError("\(url.path): not a ZOOM R-16 project file") }
        func text(_ a: Int, _ b: Int) -> String {
            guard d.count >= b else { return "" }
            let bytes = d[(d.startIndex + a)..<(d.startIndex + b)].prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        let name = text(0x34, 0x3C)
        // 16 slots of 16 bytes. Files are numbered in the order they were made,
        // so they needn't match the track: with track 4 empty, track 2 can be MONO-006.
        var table: [Int: String] = [:]
        for t in 0..<16 {
            let slot = text(0x4A8 + 16 * t, 0x4A8 + 16 * (t + 1))
            if !slot.isEmpty { table[t + 1] = slot }
        }
        return (name, table)
    }

    public static func load(_ folder: URL) throws -> R16Project {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let audio = root.appending(path: "AUDIO")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: audio.path, isDirectory: &isDir), isDir.boolValue else {
            throw JamError("\(root.path): no AUDIO folder; is this an R16 project folder?")
        }
        var name = root.lastPathComponent
        var table: [Int: String] = [:]
        let prj = root.appending(path: "PRJDATA.ZDT")
        if FileManager.default.fileExists(atPath: prj.path) {
            let (n, t) = try readProjectFile(prj)
            name = n.isEmpty ? name : n
            table = t
        }
        let channelOf = Dictionary(table.map { (URL(filePath: $0.value).deletingPathExtension().lastPathComponent.uppercased(), $0.key - 1) },
                                   uniquingKeysWith: { a, _ in a })
        var files: [Int: URL] = [:], durations: [Int: Double] = [:]
        let names = try FileManager.default.contentsOfDirectory(atPath: audio.path).sorted()
        for f in names {   // (skips macOS's "._MONO-000.WAV")
            guard let m = f.wholeMatch(of: /(?i)MONO-(\d{3})\.(\w+)/) else { continue }
            let ext = String(m.2).lowercased()
            guard ext == "wav" || compressed.contains(ext) else { continue }
            let url = audio.appending(path: f)
            var ch = Int(m.1)!
            if !table.isEmpty {   // the R16's own track assignment, e.g. track 2 -> MONO-006
                guard let c = channelOf[url.deletingPathExtension().lastPathComponent.uppercased()] else { continue }
                ch = c
            }
            if let other = files[ch] {
                throw JamError("\(audio.path): two files for track \(ch): \(other.lastPathComponent), \(f)")
            }
            let file = try AVAudioFile(forReading: url)
            files[ch] = url
            durations[ch] = Double(file.length) / file.fileFormat.sampleRate
        }
        guard !files.isEmpty else { throw JamError("\(audio.path): no MONO-NNN audio files") }
        // WAVs are dated when they were recorded. Compressed copies were made
        // later: then use the folder's or the project file's date, the older.
        func mtime(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        let recorded: Date
        if files.values.allSatisfy({ $0.pathExtension.lowercased() == "wav" }) {
            recorded = files.values.compactMap(mtime).min() ?? Date()
        } else {
            recorded = [root, prj].filter { FileManager.default.fileExists(atPath: $0.path) }.compactMap(mtime).min() ?? Date()
        }
        return R16Project(root: root, name: name, trackFiles: table, files: files, durations: durations, recorded: recorded)
    }

    /// The R16 track numbers recorded (for choosing a setup).
    public var trackNumbers: [Int] { trackFiles.isEmpty ? files.keys.map { $0 + 1 } : Array(trackFiles.keys) }
}

/// One recording: an R16 project, or several recorded one after another
/// (a session that was interrupted), laid end to end with 5 s between.
public struct R16Recording: Sendable {
    public var parts: [(start: Double, project: R16Project)]

    public init(_ folders: [URL]) throws {
        guard !folders.isEmpty else { throw JamError("no recordings given") }
        var t = 0.0
        parts = []
        for f in folders {
            let p = try R16Project.load(f)
            parts.append((t, p))
            t += p.duration + 5
        }
    }

    public var first: R16Project { parts[0].project }
    public var channels: [Int] { Set(parts.flatMap { $0.project.files.keys }).sorted() }
    public var duration: Double { parts.map { $0.start + $0.project.duration }.max() ?? 0 }

    /// Each channel's files on the timeline (position, file, its length).
    public func pieces(_ channel: Int) -> [AudioPiece] {
        parts.compactMap { part in
            guard let url = part.project.files[channel], let d = part.project.durations[channel] else { return nil }
            return AudioPiece(url: url, position: part.start, length: d, offset: 0)
        }
    }

    // MARK: the default name

    static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// A date written in a folder name ("2025-10-06", "oct 6 2025",
    /// "sept 11, 2025"), and the text that matched.
    public static func dateInName(_ text: String) -> (date: String, match: String)? {
        let month = "(jan|feb|mar|apr|may|jun|jul|aug|sept?|oct|nov|dec)[a-z]*\\.?"
        let patterns: [(String, (Int, Int, Int))] = [
            ("(?<!\\d)(\\d{4})-(\\d{1,2})-(\\d{1,2})(?!\\d)", (1, 2, 3)),
            ("\\b\(month)\\s+(\\d{1,2})(?:st|nd|rd|th)?,?\\s+(\\d{4})\\b", (3, 1, 2)),
            ("\\b(\\d{1,2})\\s+\(month)\\s+(\\d{4})\\b", (3, 2, 1)),
        ]
        let ns = text as NSString
        for (pattern, (y, m, d)) in patterns {
            let rx = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            for found in rx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let mText = ns.substring(with: found.range(at: m))
                let monthNum = Int(mText) ?? ((months.firstIndex(of: String(mText.lowercased().prefix(3))) ?? -1) + 1)
                guard let year = Int(ns.substring(with: found.range(at: y))), let day = Int(ns.substring(with: found.range(at: d))),
                      (1...12).contains(monthNum),
                      let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: monthNum, day: day)),
                      Calendar(identifier: .gregorian).component(.day, from: date) == day else { continue }
                return (String(format: "%04d-%02d-%02d", year, monthNum, day), ns.substring(with: found.range))
            }
        }
        return nil
    }

    /// YYYY-MM-DD-<name>: the date written in the folder name, else when it was
    /// recorded; the name set on the R16 (unless it's the default PRJnnn), else
    /// the folder's name (minus PROJnnn and the date); else just the date.
    public var defaultName: String {
        let p = first
        let folderName = p.root.lastPathComponent
        let inName = Self.dateInName(folderName)
        let date = inName?.date ?? {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: p.recorded)
        }()
        var folder = inName.map { folderName.replacingOccurrences(of: $0.match, with: " ") } ?? folderName
        folder = folder.replacing(/^(?i)\s*PROJ\d+[a-z]?\b/, with: "")
        folder = folder.replacing(/\s+/, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -_,"))
        let label: String
        if !p.name.isEmpty, p.name.wholeMatch(of: /(?i)PRJ\d+/) == nil, p.name != folderName {
            label = p.name
        } else if !folder.isEmpty {
            label = folder
        } else {
            return date
        }
        return label.hasPrefix(date) ? label : "\(date)-\(label)"
    }
}

/// A piece of audio placed on a timeline.
public struct AudioPiece: Sendable {
    public var url: URL
    public var position: Double     // seconds on the timeline
    public var length: Double       // seconds
    public var offset: Double       // seconds into the file
    public init(url: URL, position: Double, length: Double, offset: Double) {
        self.url = url; self.position = position; self.length = length; self.offset = offset
    }
}

/// Reads a track (pieces of files on a timeline, silence between) as mono
/// float samples (the first channel), like musicbiz's TimelineAudio. Not for
/// sharing between threads at once (it seeks its files); one thread per reader.
public struct TimelineReader: @unchecked Sendable {
    public let sampleRate: Double
    let pieces: [(pos: Int, n: Int, offs: Int, file: AVAudioFile)]

    public init(_ input: [AudioPiece]) throws {
        guard !input.isEmpty else { throw JamError("no audio") }
        let files = try input.map { try AVAudioFile(forReading: $0.url, commonFormat: .pcmFormatFloat32, interleaved: false) }
        let sr = files[0].fileFormat.sampleRate
        guard files.allSatisfy({ $0.fileFormat.sampleRate == sr }) else {
            throw JamError("recordings with different sample rates can't be combined")
        }
        sampleRate = sr
        pieces = zip(input, files).map { p, f in
            (Int((p.position * sr).rounded()), Int((p.length * sr).rounded()), Int((p.offset * sr).rounded()), f)
        }.sorted { $0.pos < $1.pos }
    }

    /// Frames a..<b.
    public func segment(_ a: Int, _ b: Int) throws -> [Float] {
        var out = [Float](repeating: 0, count: max(0, b - a))
        for (pos, n, offs, file) in pieces {
            let lo = max(a, pos), hi = min(b, pos + n)
            guard hi > lo else { continue }
            let start = AVAudioFramePosition(lo - pos + offs)
            guard start < file.length else { continue }
            let count = min(hi - lo, Int(file.length - start))
            file.framePosition = start
            guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { continue }
            try file.read(into: buf, frameCount: AVAudioFrameCount(count))
            let got = Int(buf.frameLength), src = buf.floatChannelData![0]
            for i in 0..<got { out[lo - a + i] = src[i] }
        }
        return out
    }

    /// The soundprint of start…end, mixing the tracks (as musicbiz's region_chroma).
    public static func soundprint(_ tracks: [TimelineReader], start: Double, end: Double) throws -> Soundprint {
        guard let sr = tracks.first?.sampleRate else { return Soundprint(columns: 0, values: []) }
        let a = Int(start * sr), b = Int(end * sr)
        // The tracks at once: a FLAC's first seek reads through the whole file.
        final class Box: @unchecked Sendable {
            var segments: [[Float]]; var error: Error?; let lock = NSLock()
            init(_ n: Int) { segments = Array(repeating: [], count: n) }
        }
        let box = Box(tracks.count)
        DispatchQueue.concurrentPerform(iterations: tracks.count) { i in
            do { let x = try tracks[i].segment(a, b); box.lock.withLock { box.segments[i] = x } }
            catch { box.lock.withLock { box.error = error } }
        }
        if let e = box.error { throw e }
        var mix: [Float]?
        for x in box.segments {
            if var m = mix {
                let n = min(m.count, x.count)
                m = Array(m.prefix(n))
                for i in 0..<n { m[i] += x[i] }
                mix = m
            } else {
                mix = x
            }
        }
        guard var m = mix, !m.isEmpty else { return Soundprint(columns: 0, values: []) }
        let scale = 1 / Float(tracks.count)
        for i in m.indices { m[i] *= scale }
        return Soundprint.chroma(Soundprint.resample(m, from: sr))
    }
}
