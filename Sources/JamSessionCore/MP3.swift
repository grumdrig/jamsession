import CryptoKit
import Foundation

/// Encoding MP3s (with ffmpeg's LAME, since macOS can't encode MP3) and
/// reading the few ID3 tags publishing needs.
public enum MP3 {
    /// LAME VBR quality (0 best … 9 smallest); 2 is about 190 kbps, as musicbiz used.
    public static let quality = 2

    /// ffmpeg, from Homebrew or the PATH (apps don't get the shell's PATH).
    public static var ffmpeg: URL? {
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin"]
        dirs += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return dirs.map { URL(filePath: $0).appending(path: "ffmpeg") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Encodes an audio file to MP3 with ID3v2.3 tags. Keys other than the
    /// standard ones (title, artist, album, track, disc, date) become TXXX frames.
    public static func encode(_ input: URL, to output: URL, tags: [(String, String)], gainDB: Double? = nil) throws {
        guard let ffmpeg else { throw JamError("ffmpeg isn't installed (brew install ffmpeg); it's needed to make MP3s") }
        var args = ["-hide_banner", "-loglevel", "error", "-y", "-i", input.path, "-map_metadata", "-1"]
        if let gainDB {
            // Turned up or down, with a look-ahead limiter holding peaks under
            // −1 dBFS (0.891), delay compensated, without its auto level.
            args += ["-af", String(format: "volume=%.2fdB,alimiter=limit=0.891:attack=5:release=100:level=false:latency=true", gainDB)]
        }
        args += ["-c:a", "libmp3lame", "-q:a", String(quality)]
        for (k, v) in tags { args += ["-metadata", "\(k)=\(v)"] }
        args += ["-id3v2_version", "3", output.path]
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let msg = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw JamError("ffmpeg failed: \(String(decoding: msg, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// The text tags of an MP3's ID3v2 header: TIT2 etc. by frame id, and
    /// TXXX frames by their description (e.g. "soundmound_id").
    public static func tags(_ url: URL) -> [String: String] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 10), head.count == 10,
              head.prefix(3) == Data("ID3".utf8) else { return [:] }
        let b = [UInt8](head)
        let version = b[3]
        let size = Int(b[6]) << 21 | Int(b[7]) << 14 | Int(b[8]) << 7 | Int(b[9])
        guard let body = try? h.read(upToCount: size) else { return [:] }
        let d = [UInt8](body)
        var out: [String: String] = [:]
        var i = 0
        while i + 10 <= d.count, d[i] != 0 {
            let id = String(decoding: d[i..<i + 4], as: UTF8.self)
            let n = version >= 4 ? Int(d[i + 4]) << 21 | Int(d[i + 5]) << 14 | Int(d[i + 6]) << 7 | Int(d[i + 7])
                                 : Int(d[i + 4]) << 24 | Int(d[i + 5]) << 16 | Int(d[i + 6]) << 8 | Int(d[i + 7])
            let start = i + 10, end = min(d.count, start + n)
            guard n > 0, start < end else { break }
            if id.hasPrefix("T") {
                let parts = text(Array(d[start..<end]))
                if id == "TXXX" {
                    if parts.count >= 2 { out[parts[0]] = parts[1] }
                } else if let v = parts.first {
                    out[id] = v
                }
            }
            i = end
        }
        return out
    }

    /// An ID3 text frame's strings (separated by NULs), in its encoding.
    static func text(_ f: [UInt8]) -> [String] {
        guard let enc = f.first else { return [] }
        let bytes = Array(f.dropFirst())
        let s: String
        switch enc {
        case 1, 2:   // UTF-16 (with a BOM), UTF-16BE
            var units: [UInt16] = []
            var k = 0
            var bigEndian = enc == 2
            while k + 1 < bytes.count {
                let u = bigEndian ? UInt16(bytes[k]) << 8 | UInt16(bytes[k + 1]) : UInt16(bytes[k + 1]) << 8 | UInt16(bytes[k])
                k += 2
                if u == 0xFEFF { continue }
                if u == 0xFFFE { bigEndian.toggle(); continue }
                units.append(u)
            }
            s = String(decoding: units, as: UTF16.self)
        case 3: s = String(decoding: bytes, as: UTF8.self)
        default: s = String(bytes.map { Character(Unicode.Scalar($0)) })
        }
        return s.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            .filter { !$0.isEmpty }
    }

    /// The ID snowmound.com gives a song: its soundmound_id tag, or else the
    /// first 10 characters of the file's MD5 in URL-safe base64 (as list.js does).
    public static func siteID(_ url: URL) throws -> String {
        if let id = tags(url)["soundmound_id"]?.trimmingCharacters(in: .whitespaces), !id.isEmpty { return id }
        let digest = Insecure.MD5.hash(data: try Data(contentsOf: url))
        return String(Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").prefix(10))
    }
}
