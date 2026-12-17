import AVFoundation

public struct RenderStats: Sendable {
    public var seconds: Double       // audio rendered
    public var elapsed: Double       // wall time taken
    public var peak: Float           // highest sample, 1.0 = full scale
    public var speed: Double { seconds / elapsed }   // times realtime
}

/// Renders part of a recording through its mix, faster than realtime, with the
/// same graph as playback, to a 24-bit stereo WAV. With a plan, the songs'
/// level offsets change exactly at their span boundaries, and trims apply.
/// The render fades in over `fadeIn` seconds and out over `fadeOut`.
public enum OfflineRenderer {
    public static func render(_ recording: Recording, mixes: [TrackMix], master: MasterMix,
                              plan: MixPlan = MixPlan(),
                              from start: Double, to end: Double, fadeIn: Double = 0, fadeOut: Double = 0,
                              output: URL) throws -> RenderStats {
        let t0 = Date()
        let engine = AVAudioEngine()
        let sr = recording.sampleRate
        let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let graph = try MixGraph(engine: engine, recording: recording)
        graph.apply(plan.mixes(mixes, at: start), master: master)
        graph.setSilences(plan)

        let first = AVAudioFramePosition(start * sr)
        let total = AVAudioFramePosition(end * sr) - first
        guard total > 0 else { throw JamError("nothing to render") }
        // Frames (from `first`) where the song levels change.
        var changes = plan.changes(from: start, to: end).map { AVAudioFramePosition($0 * sr) - first }

        engine.prepare()
        try engine.start()
        defer { engine.stop() }
        graph.schedule(from: first, frames: total)
        for t in graph.tracks { t.player.play() }

        let out = try AVAudioFile(forWriting: output, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)

        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                      frameCapacity: engine.manualRenderingMaximumFrameCount)!
        var done: AVAudioFramePosition = 0
        var peak: Float = 0
        while done < total {
            if let c = changes.first, c <= done {
                changes.removeFirst()
                let m = plan.mixes(mixes, at: Double(first + done) / sr)
                for (i, mix) in m.enumerated() { graph.apply(mix, track: i) }
                continue
            }
            let limit = min(total, changes.first ?? total)
            let n = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), limit - done))
            switch try engine.renderOffline(n, to: buffer) {
            case .success:
                let fin = fadeIn * sr, fout = fadeOut * sr
                for c in 0..<Int(buffer.format.channelCount) {
                    let p = buffer.floatChannelData![c]
                    for i in 0..<Int(buffer.frameLength) {
                        let f = Double(done + AVAudioFramePosition(i))
                        if f < fin || Double(total) - f < fout {
                            p[i] *= Float(SongFade.gain(at: f, length: Double(total), fadeIn: fin, fadeOut: fout))
                        }
                        peak = max(peak, abs(p[i]))
                    }
                }
                try out.write(from: buffer)
                done += AVAudioFramePosition(buffer.frameLength)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                continue
            case .error:
                throw JamError("render failed")
            @unknown default:
                throw JamError("render failed")
            }
        }
        return RenderStats(seconds: Double(total) / sr, elapsed: Date().timeIntervalSince(t0), peak: peak)
    }
}

/// A song's fades: the gain at a time t (0…length) into it. Linear in level.
public enum SongFade {
    public static func gain(at t: Double, length: Double, fadeIn: Double, fadeOut: Double) -> Double {
        var g = 1.0
        if fadeIn > 0 { g = min(g, t / fadeIn) }
        if fadeOut > 0 { g = min(g, (length - t) / fadeOut) }
        return max(0, min(1, g))
    }
}
