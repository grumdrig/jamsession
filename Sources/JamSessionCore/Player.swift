import AVFoundation

/// Realtime playback of a recording through its mix.
@MainActor
public final class Player {
    public let recording: Recording
    public let graph: MixGraph
    private let engine = AVAudioEngine()
    private var startFrame: AVAudioFramePosition = 0
    public private(set) var isPlaying = false

    public init(recording: Recording) throws {
        self.recording = recording
        graph = try MixGraph(engine: engine, recording: recording)
        engine.prepare()
        try engine.start()
    }

    /// Current position in seconds.
    public var position: Double {
        guard isPlaying, let p = graph.tracks.first?.player,
              let nodeTime = p.lastRenderTime, let t = p.playerTime(forNodeTime: nodeTime)
        else { return Double(startFrame) / recording.sampleRate }
        return Double(startFrame + max(0, t.sampleTime)) / recording.sampleRate
    }

    public func play() {
        if !engine.isRunning { try? engine.start() }
        graph.schedule(from: startFrame)
        // Start every track at the same moment, a little ahead.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        for t in graph.tracks { t.player.play(at: when) }
        isPlaying = true
    }

    public func pause() {
        startFrame = frame(position)
        for t in graph.tracks { t.player.stop() }
        isPlaying = false
    }

    public func seek(to seconds: Double) {
        let wasPlaying = isPlaying
        if wasPlaying { for t in graph.tracks { t.player.stop() } }
        isPlaying = false
        startFrame = frame(seconds)
        if wasPlaying { play() }
    }

    private func frame(_ seconds: Double) -> AVAudioFramePosition {
        max(0, min(recording.frames, AVAudioFramePosition(seconds * recording.sampleRate)))
    }
}
