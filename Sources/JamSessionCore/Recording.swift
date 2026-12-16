import AVFoundation

/// The audio of a multitrack recording, as the engine plays it: each track is
/// one or more clips (pieces of audio files) placed on a timeline. All files
/// share one sample rate.
public struct Recording: Sendable {
    public struct Clip: Sendable {
        public var url: URL
        public var position: AVAudioFramePosition   // where it starts on the timeline
        public var offset: AVAudioFramePosition     // where in the file it starts
        public var frames: AVAudioFramePosition
        public var end: AVAudioFramePosition { position + frames }
    }

    public struct Track: Sendable {
        public var name: String
        public var clips: [Clip]
        public var frames: AVAudioFramePosition { clips.map(\.end).max() ?? 0 }
    }

    public var tracks: [Track]
    public var sampleRate: Double

    public var frames: AVAudioFramePosition { tracks.map(\.frames).max() ?? 0 }
    public var duration: Double { Double(frames) / sampleRate }

    static let audioExtensions: Set<String> = ["wav", "flac", "m4a", "caf", "aif", "aiff"]

    /// Every audio file in `folder/AUDIO` (or `folder` itself if it has no AUDIO), one track each.
    public init(folder: URL) throws {
        var dir = folder.appending(path: "AUDIO")
        if !FileManager.default.fileExists(atPath: dir.path) { dir = folder }
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try self.init(files: urls)
    }

    /// One track per file, each starting at 0.
    public init(files: [URL]) throws {
        try self.init(tracks: files.map { ($0.deletingPathExtension().lastPathComponent, [($0, 0.0, 0.0, nil)]) })
    }

    /// Tracks of clips given in seconds: (file, position, offset into the file, length or nil for the rest).
    public init(tracks spec: [(name: String, clips: [(URL, Double, Double, Double?)])]) throws {
        var rate: Double?
        var tracks: [Track] = []
        for (name, clips) in spec {
            var out: [Clip] = []
            for (url, position, offset, length) in clips {
                let f = try AVAudioFile(forReading: url)
                let sr = f.fileFormat.sampleRate
                if let rate, rate != sr { throw JamError("\(url.lastPathComponent): sample rate \(sr), not \(rate)") }
                rate = sr
                let off = AVAudioFramePosition((offset * sr).rounded())
                var n = f.length - off
                if let length { n = min(n, AVAudioFramePosition((length * sr).rounded())) }
                guard n > 0 else { continue }
                out.append(Clip(url: url, position: AVAudioFramePosition((position * sr).rounded()),
                                offset: off, frames: n))
            }
            tracks.append(Track(name: name, clips: out))
        }
        guard let rate, !tracks.isEmpty else { throw JamError("no audio files") }
        self.tracks = tracks
        self.sampleRate = rate
    }
}

public struct JamError: Error, CustomStringConvertible, LocalizedError {
    public var description: String
    public var errorDescription: String? { description }
    public init(_ description: String) { self.description = description }
}
