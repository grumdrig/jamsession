import AVFoundation

/// The audio files of one multitrack recording: an R16 project folder (AUDIO/*.WAV)
/// or a session's recording/ folder (AUDIO/*.flac). All tracks share one sample rate.
public struct Recording: Sendable {
    public struct Track: Sendable {
        public var name: String
        public var url: URL
        public var frames: AVAudioFramePosition
    }

    public var tracks: [Track]
    public var sampleRate: Double

    public var frames: AVAudioFramePosition { tracks.map(\.frames).max() ?? 0 }
    public var duration: Double { Double(frames) / sampleRate }

    static let audioExtensions: Set<String> = ["wav", "flac", "m4a", "caf", "aif", "aiff"]

    /// Opens every audio file in `folder/AUDIO` (or `folder` itself if it has no AUDIO).
    public init(folder: URL) throws {
        var dir = folder.appending(path: "AUDIO")
        if !FileManager.default.fileExists(atPath: dir.path) { dir = folder }
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try self.init(files: urls)
    }

    public init(files: [URL]) throws {
        guard !files.isEmpty else { throw JamError("no audio files") }
        var tracks: [Track] = []
        var rate: Double?
        for url in files {
            let f = try AVAudioFile(forReading: url)
            let sr = f.fileFormat.sampleRate
            if let rate, rate != sr { throw JamError("\(url.lastPathComponent): sample rate \(sr), not \(rate)") }
            rate = sr
            tracks.append(Track(name: url.deletingPathExtension().lastPathComponent, url: url, frames: f.length))
        }
        self.tracks = tracks
        self.sampleRate = rate!
    }
}

public struct JamError: Error, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}
