import AVFoundation

/// Realtime playback of a recording through its mix.
@MainActor
public final class Player {
    public let recording: Recording
    public let graph: MixGraph
    private let engine = AVAudioEngine()
    private var startFrame: AVAudioFramePosition = 0
    public private(set) var isPlaying = false

    // The mix, and how songs change it (see setMix).
    private var mixes: [TrackMix] = []
    private var master = MasterMix()
    private var plan = MixPlan()
    private var appliedSpan: Int?
    private var timer: Timer?

    public init(recording: Recording) throws {
        self.recording = recording
        graph = try MixGraph(engine: engine, recording: recording)
        engine.prepare()
        try engine.start()
    }

    isolated deinit { timer?.invalidate() }

    /// Sets the mix: each track's settings, the master, and the songs' level
    /// offsets and trims, which follow the playhead. Trims that changed while
    /// playing take effect at once (a skip in playback) unless rescheduleNow
    /// is false (in the middle of a drag); then at the next play or seek.
    public func setMix(_ mixes: [TrackMix], master: MasterMix, plan: MixPlan = MixPlan(),
                       rescheduleNow: Bool = true) {
        self.mixes = mixes
        self.master = master
        self.plan = plan
        graph.apply(master)
        appliedSpan = nil
        applySongLevels()
        if isPlaying && rescheduleNow && plan.silences != scheduledSilences { seek(to: position) }
    }

    private var scheduledSilences: [[Range<Double>]] = []

    /// Applies the levels of the song span under the playhead, if it changed.
    private func applySongLevels() {
        let span = plan.spanIndex(at: position)
        if span == appliedSpan && appliedSpan != nil { return }
        appliedSpan = span
        let m = span.map { plan.mixes(mixes, span: $0) } ?? mixes
        for (i, mix) in m.enumerated() where i < graph.trackCount { graph.apply(mix, track: i) }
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
        appliedSpan = nil
        applySongLevels()
        graph.setSilences(plan)
        scheduledSilences = plan.silences
        graph.schedule(from: startFrame)
        // Start every track at the same moment, a little ahead.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        for t in graph.tracks { t.player.play(at: when) }
        isPlaying = true
        // Song levels change in the gaps between songs, so checking often is
        // close enough for listening (export applies them exactly).
        timer?.invalidate()
        if plan.spans.count > 1 {
            timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.applySongLevels() }
            }
        }
    }

    public func pause() {
        startFrame = frame(position)
        stopPlayers()
    }

    public func seek(to seconds: Double) {
        let wasPlaying = isPlaying
        if wasPlaying { stopPlayers() }
        startFrame = frame(seconds)
        if wasPlaying { play() } else { applySongLevels() }
    }

    private func stopPlayers() {
        for t in graph.tracks { t.player.stop() }
        isPlaying = false
        timer?.invalidate()
        timer = nil
    }

    private func frame(_ seconds: Double) -> AVAudioFramePosition {
        max(0, min(recording.frames, AVAudioFramePosition(seconds * recording.sampleRate)))
    }
}
