import Accelerate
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

    /// The selected song, if any, whose fades play as they'll be published.
    public struct Fades: Equatable, Sendable {
        public var start, end, fadeIn, fadeOut: Double
        public init(start: Double, end: Double, fadeIn: Double, fadeOut: Double) {
            self.start = start; self.end = end; self.fadeIn = fadeIn; self.fadeOut = fadeOut
        }
    }
    public var fades: Fades? { didSet { if isPlaying { applyFade() } } }
    /// Where playing stops (if it started before the end), or with `loop`,
    /// goes back to the start: the timeline selection, or the selected song.
    public var region: Range<Double>? {
        didSet { if isPlaying { stopAt = region.flatMap { position < $0.upperBound ? $0.upperBound : nil } } }
    }
    public var loop = false
    private var stopAt: Double?
    /// Called when playback stops by itself (at the end of the region).
    public var onStop: (() -> Void)?

    /// Each track's latest peak level (0…1, after its effects and level), and
    /// the master's last, for meters.
    public let meters: Meters

    public init(recording: Recording) throws {
        self.recording = recording
        graph = try MixGraph(engine: engine, recording: recording)
        meters = Meters(count: graph.trackCount + 1)   // and the master, last
        for (i, t) in graph.tracks.enumerated() { Self.meter(t.fader, into: meters, track: i) }
        Self.meter(engine.mainMixerNode, into: meters, track: graph.trackCount)
        engine.prepare()
        try engine.start()
    }

    isolated deinit { timer?.invalidate() }

    /// Whether a track's compressor and noise gate are changing its signal
    /// now (while playing).
    /// The dynamics unit's input level and gain reduction now (dB), while playing.
    public func dynamicsLevels(track k: Int) -> (input: Float, reduction: Float)? {
        guard isPlaying, graph.tracks.indices.contains(k) else { return nil }
        return graph.tracks[k].dynamicsLevels
    }

    public func dynamicsActivity(track k: Int) -> (compressing: Bool, gating: Bool) {
        guard isPlaying, graph.tracks.indices.contains(k) else { return (false, false) }
        return graph.tracks[k].dynamicsActivity
    }

    /// Nonisolated, so the tap block isn't tied to the main actor (it runs on the audio thread).
    nonisolated private static func meter(_ node: AVAudioNode, into meters: Meters, track i: Int) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buf, _ in meters.measure(buf, track: i) }
    }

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
        let m = span.map { plan.mixes(mixes, span: $0) } ?? plan.resolved(mixes)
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
        stopAt = region.flatMap { Double(startFrame) / recording.sampleRate < $0.upperBound - 0.05 ? $0.upperBound : nil }
        applyFade(at: Double(startFrame) / recording.sampleRate)
        graph.setSilences(plan)
        scheduledSilences = plan.silences
        graph.schedule(from: startFrame)
        // Start every track at the same moment, a little ahead.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        for t in graph.tracks { t.player.play(at: when) }
        isPlaying = true
        // Song levels change in the gaps between songs, so checking often is
        // close enough for listening (export applies them exactly).
        // The same timer stops at the selected song's end and steps its fades.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        applySongLevels()
        applyFade()
        if let stopAt, position >= stopAt {
            if loop, let region, region.upperBound - region.lowerBound > 0.1 {
                seek(to: region.lowerBound)
            } else {
                stopPlayers()
                startFrame = frame(stopAt)
                onStop?()
            }
        }
    }

    /// The selected song's fade at the playhead (full level outside it).
    private func applyFade(at t: Double? = nil) {
        let t = t ?? position
        var g = 1.0
        if let f = fades, t >= f.start, t <= f.end {
            g = SongFade.gain(at: t - f.start, length: f.end - f.start, fadeIn: f.fadeIn, fadeOut: f.fadeOut)
        }
        graph.masterBus.outputVolume = Float(g)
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
        graph.masterBus.outputVolume = 1
        stopAt = nil
        isPlaying = false
        timer?.invalidate()
        timer = nil
        meters.reset()
    }

    private func frame(_ seconds: Double) -> AVAudioFramePosition {
        max(0, min(recording.frames, AVAudioFramePosition(seconds * recording.sampleRate)))
    }
}

/// Peak levels per track, written from the audio thread and read by the UI.
public final class Meters: @unchecked Sendable {
    private var peaks: [Float]
    private let lock = NSLock()

    init(count: Int) { peaks = Array(repeating: 0, count: count) }

    func measure(_ buf: AVAudioPCMBuffer, track i: Int) {
        guard let data = buf.floatChannelData else { return }
        var m: Float = 0
        for c in 0..<Int(buf.format.channelCount) {
            var cm: Float = 0
            vDSP_maxmgv(data[c], 1, &cm, vDSP_Length(buf.frameLength))
            m = max(m, cm)
        }
        lock.lock(); peaks[i] = m; lock.unlock()
    }

    func reset() { lock.lock(); peaks = peaks.map { _ in 0 }; lock.unlock() }

    public var levels: [Float] { lock.lock(); defer { lock.unlock() }; return peaks }
}
