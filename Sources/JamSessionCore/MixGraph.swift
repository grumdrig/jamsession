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
    public var ambience: Float = 0        // send to the shared ambience (room), 0...1
    public var reverb: Float = 0          // send to the shared reverb (hall), 0...1
    public var mute = false
    public init() {}

    enum CodingKeys: String, CodingKey {
        case gainDB = "gain_db", pan, lowDB = "low_db", midDB = "mid_db", highDB = "high_db"
        case compression, ambience, reverb, mute
    }

    // Missing keys get their defaults, so older session files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gainDB = try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0
        pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0
        lowDB = try c.decodeIfPresent(Float.self, forKey: .lowDB) ?? 0
        midDB = try c.decodeIfPresent(Float.self, forKey: .midDB) ?? 0
        highDB = try c.decodeIfPresent(Float.self, forKey: .highDB) ?? 0
        compression = try c.decodeIfPresent(Float.self, forKey: .compression) ?? 0
        ambience = try c.decodeIfPresent(Float.self, forKey: .ambience) ?? 0
        reverb = try c.decodeIfPresent(Float.self, forKey: .reverb) ?? 0
        mute = try c.decodeIfPresent(Bool.self, forKey: .mute) ?? false
    }
}

/// Settings for the whole mix: the two shared effects and the master level.
public struct MasterMix: Codable, Sendable, Equatable {
    public var ambienceRoom: Int = AVAudioUnitReverbPreset.mediumRoom.rawValue
    public var reverbRoom: Int = AVAudioUnitReverbPreset.largeHall.rawValue
    public var gainDB: Float = 0
    public init() {}

    enum CodingKeys: String, CodingKey {
        case ambienceRoom = "ambience_room", reverbRoom = "reverb_room", gainDB = "gain_db"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MasterMix()
        ambienceRoom = try c.decodeIfPresent(Int.self, forKey: .ambienceRoom) ?? d.ambienceRoom
        reverbRoom = try c.decodeIfPresent(Int.self, forKey: .reverbRoom) ?? d.reverbRoom
        gainDB = try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0
    }
}

/// One track's chain: player → EQ (also carries the level) → compressor → fader,
/// and the fader feeds the main mix and both send buses.
final class TrackChain {
    let clips: [(file: AVAudioFile, clip: Recording.Clip)]
    let player = AVAudioPlayerNode()
    let eq = AVAudioUnitEQ(numberOfBands: 3)
    let comp = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    let fader = AVAudioMixerNode()

    init(track: Recording.Track) throws {
        clips = try track.clips.map { (try AVAudioFile(forReading: $0.url), $0) }
        let bands = eq.bands
        bands[0].filterType = .lowShelf;  bands[0].frequency = 120
        bands[1].filterType = .parametric; bands[1].frequency = 1000; bands[1].bandwidth = 1.5
        bands[2].filterType = .highShelf; bands[2].frequency = 6000
        for b in bands { b.bypass = false; b.gain = 0 }
    }

    var format: AVAudioFormat? { clips.first?.file.processingFormat }

    func setCompParam(_ id: AudioUnitParameterID, _ value: Float) {
        AudioUnitSetParameter(comp.audioUnit, id, kAudioUnitScope_Global, 0, value, 0)
    }

    /// Schedules the timeline from `start` for `frames` frames; player time 0 is `start`.
    func schedule(from start: AVAudioFramePosition, frames: AVAudioFramePosition, sampleRate: Double) {
        player.stop()
        let stop = start + frames
        for (file, c) in clips {
            let lo = max(start, c.position), hi = min(stop, c.end)
            guard hi > lo else { continue }
            player.scheduleSegment(file, startingFrame: c.offset + lo - c.position,
                                   frameCount: AVAudioFrameCount(hi - lo),
                                   at: AVAudioTime(sampleTime: lo - start, atRate: sampleRate))
        }
    }
}

/// A shared effect that tracks send to: a mixer bus feeding a reverb.
final class SendBus {
    let bus = AVAudioMixerNode()
    let reverb = AVAudioUnitReverb()
}

/// The mixing graph for a recording, built into an engine (realtime or offline).
public final class MixGraph {
    public let engine: AVAudioEngine
    let tracks: [TrackChain]
    let ambience = SendBus()
    let reverb = SendBus()
    public let sampleRate: Double
    public let frames: AVAudioFramePosition

    public init(engine: AVAudioEngine, recording: Recording) throws {
        self.engine = engine
        tracks = try recording.tracks.map { try TrackChain(track: $0) }
        sampleRate = recording.sampleRate
        frames = recording.frames
        Self.warm(tracks.flatMap { $0.clips.map(\.file) })
        let main = engine.mainMixerNode
        let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

        for (k, send) in [ambience, reverb].enumerated() {
            engine.attach(send.bus)
            engine.attach(send.reverb)
            engine.connect(send.bus, to: send.reverb, format: stereo)
            engine.connect(send.reverb, to: main, fromBus: 0, toBus: tracks.count + k, format: stereo)
            send.reverb.wetDryMix = 100
        }

        let mono = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        for (i, t) in tracks.enumerated() {
            let fmt = t.format ?? mono   // mono for the R16; panned in the mixers
            for n in [t.player, t.eq, t.comp, t.fader] as [AVAudioNode] { engine.attach(n) }
            engine.connect(t.player, to: t.eq, format: fmt)
            engine.connect(t.eq, to: t.comp, format: fmt)
            engine.connect(t.comp, to: t.fader, format: fmt)
            engine.connect(t.fader, to: [AVAudioConnectionPoint(node: main, bus: i),
                                         AVAudioConnectionPoint(node: ambience.bus, bus: i),
                                         AVAudioConnectionPoint(node: reverb.bus, bus: i)],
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
        for (node, level) in [(engine.mainMixerNode, Float(1)), (ambience.bus, mix.ambience), (reverb.bus, mix.reverb)] {
            if let d = t.fader.destination(forMixer: node, bus: i) {
                d.volume = on * max(0, min(1, level)); d.pan = mix.pan
            }
        }
    }

    public func apply(_ master: MasterMix) {
        for (send, room) in [(ambience, master.ambienceRoom), (reverb, master.reverbRoom)] {
            if let p = AVAudioUnitReverbPreset(rawValue: room) { send.reverb.loadFactoryPreset(p) }
            send.reverb.wetDryMix = 100
        }
        engine.mainMixerNode.outputVolume = min(1, powf(10, master.gainDB / 20))
    }

    public func apply(_ mixes: [TrackMix], master: MasterMix) {
        apply(master)
        for (i, m) in mixes.enumerated() where i < tracks.count { apply(m, track: i) }
    }

    /// Schedules every track from `start` for `frames` frames (to the end if nil).
    func schedule(from start: AVAudioFramePosition, frames n: AVAudioFramePosition? = nil) {
        let n = n ?? max(0, frames - start)
        for t in tracks { t.schedule(from: start, frames: n, sampleRate: sampleRate) }
    }
}
