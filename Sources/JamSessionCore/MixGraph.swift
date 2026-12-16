import AVFoundation
import AudioToolbox

/// A track's mix settings, with GarageBand-style controls.
public struct TrackMix: Codable, Sendable, Equatable {
    public var gainDB: Float = 0          // -inf...+24
    public var pan: Float = 0             // -1 (left) ... 1 (right)
    public var lowDB: Float = 0           // low shelf, 120 Hz
    public var midDB: Float = 0           // bell, 1 kHz
    public var highDB: Float = 0          // high shelf, 6 kHz
    public var compression: Float = 0     // 0 (off) ... 1 (heavy)
    public var ambience: Float = 0        // send to the shared reverb, 0...1
    public var mute = false
    public init() {}
}

/// Settings for the whole mix.
public struct MasterMix: Codable, Sendable, Equatable {
    public var reverbPreset: Int = AVAudioUnitReverbPreset.mediumHall.rawValue
    public var gainDB: Float = 0
    public init() {}
}

/// One track's chain: player → EQ (also carries the level) → compressor → fader,
/// and the fader feeds both the main mix and the reverb bus.
final class TrackChain {
    let file: AVAudioFile
    let player = AVAudioPlayerNode()
    let eq = AVAudioUnitEQ(numberOfBands: 3)
    let comp = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    let fader = AVAudioMixerNode()

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        let bands = eq.bands
        bands[0].filterType = .lowShelf;  bands[0].frequency = 120
        bands[1].filterType = .parametric; bands[1].frequency = 1000; bands[1].bandwidth = 1.5
        bands[2].filterType = .highShelf; bands[2].frequency = 6000
        for b in bands { b.bypass = false; b.gain = 0 }
    }

    func setCompParam(_ id: AudioUnitParameterID, _ value: Float) {
        AudioUnitSetParameter(comp.audioUnit, id, kAudioUnitScope_Global, 0, value, 0)
    }
}

/// The mixing graph for a recording, built into an engine (realtime or offline).
public final class MixGraph {
    public let engine: AVAudioEngine
    let tracks: [TrackChain]
    let reverbBus = AVAudioMixerNode()
    let reverb = AVAudioUnitReverb()
    public let sampleRate: Double

    public init(engine: AVAudioEngine, recording: Recording) throws {
        self.engine = engine
        tracks = try recording.tracks.map { try TrackChain(url: $0.url) }
        sampleRate = recording.sampleRate
        Self.warm(tracks.map(\.file))
        let main = engine.mainMixerNode
        let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

        engine.attach(reverbBus)
        engine.attach(reverb)
        engine.connect(reverbBus, to: reverb, format: stereo)
        engine.connect(reverb, to: main, fromBus: 0, toBus: tracks.count, format: stereo)
        reverb.wetDryMix = 100

        for (i, t) in tracks.enumerated() {
            let fmt = t.file.processingFormat   // mono for the R16; panned in the mixers
            for n in [t.player, t.eq, t.comp, t.fader] as [AVAudioNode] { engine.attach(n) }
            engine.connect(t.player, to: t.eq, format: fmt)
            engine.connect(t.eq, to: t.comp, format: fmt)
            engine.connect(t.comp, to: t.fader, format: fmt)
            engine.connect(t.fader, to: [AVAudioConnectionPoint(node: main, bus: i),
                                         AVAudioConnectionPoint(node: reverbBus, bus: i)],
                           fromBus: 0, format: fmt)
        }
    }

    /// macOS's FLAC decoder indexes a file on its first seek (about 0.6 s for a
    /// 2-hour track, read in full), and seeks into unindexed parts can stall
    /// playback. Reading the last frames of each file once, up front, indexes it.
    static func warm(_ files: [AVAudioFile]) {
        struct Box: @unchecked Sendable { let files: [AVAudioFile] }   // one thread per file
        let box = Box(files: files)
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            let f = box.files[i]
            guard f.length > 1, let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1)
            else { return }
            f.framePosition = f.length - 1
            try? f.read(into: buf, frameCount: 1)
            f.framePosition = 0
        }
    }

    public var trackCount: Int { tracks.count }

    public func apply(_ mix: TrackMix, track i: Int) {
        let t = tracks[i]
        t.eq.globalGain = max(-96, min(24, mix.gainDB))
        t.eq.bands[0].gain = mix.lowDB
        t.eq.bands[1].gain = mix.midDB
        t.eq.bands[2].gain = mix.highDB

        // Compression amount → threshold down to -30 dB, with makeup gain.
        let a = max(0, min(1, mix.compression))
        t.comp.bypass = a == 0
        t.setCompParam(kDynamicsProcessorParam_Threshold, -30 * a)
        t.setCompParam(kDynamicsProcessorParam_HeadRoom, 6)
        t.setCompParam(kDynamicsProcessorParam_AttackTime, 0.01)
        t.setCompParam(kDynamicsProcessorParam_ReleaseTime, 0.15)
        t.setCompParam(kDynamicsProcessorParam_ExpansionRatio, 1)
        t.setCompParam(6 /* master/overall gain */, 10 * a)

        let on: Float = mix.mute ? 0 : 1
        if let d = t.fader.destination(forMixer: engine.mainMixerNode, bus: i) {
            d.volume = on; d.pan = mix.pan
        }
        if let d = t.fader.destination(forMixer: reverbBus, bus: i) {
            d.volume = on * max(0, min(1, mix.ambience)); d.pan = mix.pan
        }
    }

    public func apply(_ master: MasterMix) {
        if let p = AVAudioUnitReverbPreset(rawValue: master.reverbPreset) { reverb.loadFactoryPreset(p) }
        reverb.wetDryMix = 100
        engine.mainMixerNode.outputVolume = min(1, powf(10, master.gainDB / 20))
    }

    public func apply(_ mixes: [TrackMix], master: MasterMix) {
        apply(master)
        for (i, m) in mixes.enumerated() where i < tracks.count { apply(m, track: i) }
    }

    /// Schedules every track from `start` for `frames` frames (to the end if nil).
    func schedule(from start: AVAudioFramePosition, frames: AVAudioFramePosition? = nil) {
        for t in tracks {
            t.player.stop()
            let n = min(frames ?? .max, t.file.length - start)
            if n > 0 {
                t.player.scheduleSegment(t.file, startingFrame: start, frameCount: AVAudioFrameCount(n), at: nil)
            }
        }
    }
}
