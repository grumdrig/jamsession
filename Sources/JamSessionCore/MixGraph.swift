import AVFoundation
import AudioToolbox

/// A track's mix settings, with GarageBand-style controls.
public struct TrackMix: Codable, Sendable, Equatable {
    public var gainDB: Float = 0          // -inf...+24
    public var pan: Float = 0             // -1 (left) ... 1 (right)
    public var compression: Float = 0     // 0 (off) ... 1 (heavy): the threshold, 0 to -40 dB
    /// The compressor's other settings (its details): the knob sets the make-up
    /// gain to go with the threshold; the rest stay as they're set.
    public var makeUpDB: Float = 0
    public var ratio: Float = DynamicsSettings.defaultRatio
    public var attackMS: Float = DynamicsSettings.defaultAttackMS
    public var releaseMS: Float = DynamicsSettings.defaultReleaseMS
    public var gate: Float = 0            // noise gate: 0 (off) ... 1 (closes below -30 dB)
    public var ambience: Float = 0        // send to the shared ambience (room), 0...1
    public var reverb: Float = 0          // send to the shared reverb (hall), 0...1
    public var mute = false
    /// The EQ: eight bands (`ParametricEQ`); the three EQ knobs are the
    /// gains of its 3rd, 5th and 7th (`lowDB`, `midDB`, `highDB`).
    public var eqBands: [EQBand]?         // nil: ParametricEQ.defaults (flat)
    /// The EQ as saved before the knobs were the 8-band EQ's: kept from
    /// decoding so a session can work out its songs' EQs (not saved).
    public var legacyEQ: LegacyEQ?
    public init() {}

    /// The EQ's bands.
    public var bands: [EQBand] {
        get { eqBands ?? ParametricEQ.defaults }
        set { eqBands = newValue == ParametricEQ.defaults ? nil : newValue }
    }

    /// The EQ knobs: the gains of bands 2, 4 and 6 (the 3rd, 5th, 7th).
    public var lowDB: Float { get { knobGain(2) } set { setKnobGain(2, newValue) } }
    public var midDB: Float { get { knobGain(4) } set { setKnobGain(4, newValue) } }
    public var highDB: Float { get { knobGain(6) } set { setKnobGain(6, newValue) } }
    /// The EQ knobs' settings, and the band each turns.
    nonisolated(unsafe) public static let eqKnobs: [(WritableKeyPath<TrackMix, Float>, Int)] = [(\.lowDB, 2), (\.midDB, 4), (\.highDB, 6)]
    public static func eqKnobBand(_ key: WritableKeyPath<TrackMix, Float>) -> Int? { eqKnobs.first { $0.0 == key }?.1 }

    func knobGain(_ k: Int) -> Float { let b = bands; return b.indices.contains(k) && b[k].on ? b[k].gainDB : 0 }
    mutating func setKnobGain(_ k: Int, _ v: Float) {
        var b = bands
        guard b.indices.contains(k) else { return }
        b[k].gainDB = v
        if v != 0 { b[k].on = true }   // turning its knob switches a band on
        bands = b
    }

    enum CodingKeys: String, CodingKey {
        case gainDB = "gain_db", pan, lowDB = "low_db", midDB = "mid_db", highDB = "high_db"
        case compression, gate, ambience, reverb, mute
        case advancedEQ = "advanced_eq", eqBands = "eq_bands"   // advanced_eq, low/mid/high_db: old files
        case makeUpDB = "make_up_db", ratio, attackMS = "attack_ms", releaseMS = "release_ms"
    }

    // Missing keys get their defaults, so older session files still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gainDB = try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0
        pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0
        compression = try c.decodeIfPresent(Float.self, forKey: .compression) ?? 0
        makeUpDB = try c.decodeIfPresent(Float.self, forKey: .makeUpDB) ?? DynamicsSettings.makeUp(for: compression)
        ratio = try c.decodeIfPresent(Float.self, forKey: .ratio) ?? DynamicsSettings.defaultRatio
        attackMS = try c.decodeIfPresent(Float.self, forKey: .attackMS) ?? DynamicsSettings.defaultAttackMS
        releaseMS = try c.decodeIfPresent(Float.self, forKey: .releaseMS) ?? DynamicsSettings.defaultReleaseMS
        gate = try c.decodeIfPresent(Float.self, forKey: .gate) ?? 0
        ambience = try c.decodeIfPresent(Float.self, forKey: .ambience) ?? 0
        reverb = try c.decodeIfPresent(Float.self, forKey: .reverb) ?? 0
        mute = try c.decodeIfPresent(Bool.self, forKey: .mute) ?? false
        eqBands = try c.decodeIfPresent([EQBand].self, forKey: .eqBands)
        if c.contains(.lowDB) {   // saved with a separate 3-band EQ: its EQ as it was
            let old = LegacyEQ(low: try c.decodeIfPresent(Float.self, forKey: .lowDB),
                               mid: try c.decodeIfPresent(Float.self, forKey: .midDB),
                               high: try c.decodeIfPresent(Float.self, forKey: .highDB),
                               advanced: try c.decodeIfPresent(Bool.self, forKey: .advancedEQ),
                               bands: eqBands)
            legacyEQ = old
            bands = old.bands(over: nil)
        }
    }

    public func encode(to encoder: Encoder) throws {   // the advanced EQ only if it's been used
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gainDB, forKey: .gainDB); try c.encode(pan, forKey: .pan)
        try c.encode(compression, forKey: .compression); try c.encode(gate, forKey: .gate)
        try c.encode(makeUpDB, forKey: .makeUpDB); try c.encode(ratio, forKey: .ratio)
        try c.encode(attackMS, forKey: .attackMS); try c.encode(releaseMS, forKey: .releaseMS)
        try c.encode(ambience, forKey: .ambience); try c.encode(reverb, forKey: .reverb); try c.encode(mute, forKey: .mute)
        try c.encodeIfPresent(eqBands, forKey: .eqBands)
    }
}

/// An EQ as saved before the three knobs were the 8-band EQ's: the knobs
/// (a 120 Hz low shelf, a 1 kHz bell, a 6 kHz high shelf), the 8-band EQ, and
/// which was on. In a song, each is the song's if set, else the session's.
public struct LegacyEQ: Sendable, Equatable {
    public var low, mid, high: Float?
    public var advanced: Bool?
    public var bands: [EQBand]?

    /// The same EQ as eight bands, over the session's (for a song's).
    public func bands(over base: LegacyEQ?) -> [EQBand] {
        if advanced ?? base?.advanced ?? false { return bands ?? base?.bands ?? ParametricEQ.defaults }
        var b = ParametricEQ.defaults
        // The knobs' bands become the old knobs' shapes where they were turned.
        if let g = low ?? base?.low, g != 0 { b[2] = EQBand(.lowShelf, 120, gainDB: g) }
        if let g = mid ?? base?.mid, g != 0 { b[4] = EQBand(.bell, 1000, gainDB: g, width: 1.5) }
        if let g = high ?? base?.high, g != 0 { b[6] = EQBand(.highShelf, 6000, gainDB: g) }
        return b
    }

    // Only for working out the EQ once: no difference to the mix.
    public static func == (a: LegacyEQ, b: LegacyEQ) -> Bool { true }
}

/// What a track's dynamics settings set on its dynamics unit (Apple's dynamics
/// processor), to be close to GarageBand's compressor. The Compression knob
/// lowers the threshold to −40 dB and sets make-up gain to go with it (rising
/// faster as it goes: 0 dB at none, +1 dB at a −20 dB threshold, +6 dB at the
/// most); the ratio (1.8:1), attack (23 ms) and release (150 ms) are set in its
/// details. The gate is the same unit's downward expander: its threshold rises
/// from −60 to −30 dB and its ratio from 1 to 20 (below the threshold, every dB
/// quieter comes out 20 dB quieter: closed).
public struct DynamicsSettings: Equatable, Sendable {
    public var threshold: Float        // dB
    public var ratio: Float
    public var headRoom: Float         // dB: what gives the ratio (the unit has no ratio of its own)
    public var attack: Float           // seconds
    public var release: Float          // seconds
    public var makeUp: Float           // dB
    public var gateThreshold: Float    // dB
    public var gateRatio: Float        // 1: open
    public var bypassed: Bool

    public static let defaultRatio: Float = 1.8
    public static let defaultAttackMS: Float = 23
    public static let defaultReleaseMS: Float = 150
    public static let ratioRange: ClosedRange<Float> = 1.2...10

    /// The make-up gain the Compression knob sets with its threshold.
    public static func makeUp(for compression: Float) -> Float {
        (powf(25, max(0, min(1, compression))) - 1) / 4      // 0, +1 dB at ½, +6 dB at 1
    }

    public static func threshold(for compression: Float) -> Float { -40 * max(0, min(1, compression)) }
    public static func compression(for threshold: Float) -> Float { max(0, min(1, -threshold / 40)) }
    public static func gateThreshold(for gate: Float) -> Float { -60 + 30 * max(0, min(1, gate)) }
    public static func gate(for threshold: Float) -> Float { max(0, min(1, (threshold + 60) / 30)) }

    /// The unit compresses progressively harder above the threshold, levelling
    /// off around threshold + head room. Measured on a sine, for each ratio the
    /// head room that gives it on average from the threshold to 0 dB grows
    /// linearly as the threshold goes down: a + b × |threshold|.
    static let headRoomFit: [(ratio: Float, a: Float, b: Float)] = [
        (1.2, 8.09, 1.882), (1.5, 5.82, 1.081), (1.8, 4.89, 0.790), (2.5, 3.88, 0.502),
        (4, 2.96, 0.294), (6, 2.38, 0.197), (10, 1.79, 0.127),
    ]

    public static func headRoom(ratio: Float, threshold: Float) -> Float {
        let fit = headRoomFit, r = max(fit.first!.ratio, min(fit.last!.ratio, ratio))
        let k = max(1, fit.firstIndex { $0.ratio >= r } ?? fit.count - 1)
        let (lo, hi) = (fit[k - 1], fit[k])
        let f = (logf(r) - logf(lo.ratio)) / (logf(hi.ratio) - logf(lo.ratio))
        let a = lo.a + f * (hi.a - lo.a), b = lo.b + f * (hi.b - lo.b)
        return max(0.1, min(40, a + b * -threshold))   // the unit's range: low ratios at deep thresholds come out firmer
    }

    public init(_ mix: TrackMix) {
        threshold = Self.threshold(for: mix.compression)
        ratio = mix.ratio
        headRoom = Self.headRoom(ratio: mix.ratio, threshold: threshold)
        attack = mix.attackMS / 1000
        release = mix.releaseMS / 1000
        makeUp = mix.makeUpDB
        gateThreshold = Self.gateThreshold(for: mix.gate)
        gateRatio = 1 + 19 * max(0, min(1, mix.gate))
        bypassed = threshold == 0 && makeUp == 0 && mix.gate <= 0
    }
}

/// Settings for the whole mix: the two shared effects and the master level.
public struct MasterMix: Codable, Sendable, Equatable {
    public var ambienceRoom: Int = AVAudioUnitReverbPreset.mediumRoom.rawValue
    public var reverbRoom: Int = AVAudioUnitReverbPreset.largeHall.rawValue
    public var gainDB: Float = 0
    /// Publishing turns each song up or down to this loudness (then a limiter
    /// keeps its peaks under −1 dBFS), so the songs play at the same volume.
    public var normalizeLoudness = true
    public var loudnessLUFS: Float = -14
    public init() {}

    enum CodingKeys: String, CodingKey {
        case ambienceRoom = "ambience_room", reverbRoom = "reverb_room", gainDB = "gain_db"
        case normalizeLoudness = "normalize_loudness", loudnessLUFS = "loudness_lufs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MasterMix()
        ambienceRoom = try c.decodeIfPresent(Int.self, forKey: .ambienceRoom) ?? d.ambienceRoom
        reverbRoom = try c.decodeIfPresent(Int.self, forKey: .reverbRoom) ?? d.reverbRoom
        gainDB = try c.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0
        normalizeLoudness = try c.decodeIfPresent(Bool.self, forKey: .normalizeLoudness) ?? d.normalizeLoudness
        loudnessLUFS = try c.decodeIfPresent(Float.self, forKey: .loudnessLUFS) ?? d.loudnessLUFS
    }
}

/// One track's chain: player → EQ (also carries the level) → compressor → fader,
/// and the fader feeds the main mix and both send buses.
final class TrackChain {
    let clips: [(file: AVAudioFile, clip: Recording.Clip)]
    let player = AVAudioPlayerNode()
    /// The track's eight EQ bands.
    let eq = AVAudioUnitEQ(numberOfBands: ParametricEQ.defaults.count)
    let comp = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    let fader = AVAudioMixerNode()

    init(track: Recording.Track) throws {
        clips = try track.clips.map { (try AVAudioFile(forReading: $0.url), $0) }
        for b in eq.bands { b.bypass = true }
    }

    var format: AVAudioFormat? { clips.first?.file.processingFormat }

    func setCompParam(_ id: AudioUnitParameterID, _ value: Float) {
        AudioUnitSetParameter(comp.audioUnit, id, kAudioUnitScope_Global, 0, value, 0)
    }

    func compParam(_ id: AudioUnitParameterID) -> Float {
        var v: Float = 0
        AudioUnitGetParameter(comp.audioUnit, id, kAudioUnitScope_Global, 0, &v)
        return v
    }

    /// The level going into the dynamics unit and how much it's turning the
    /// track down now, in dB (nil when it's off).
    var dynamicsLevels: (input: Float, reduction: Float)? {
        guard !comp.bypass else { return nil }
        return (compParam(kDynamicsProcessorParam_InputAmplitude), compParam(kDynamicsProcessorParam_CompressionAmount))
    }

    /// Whether the compressor and the noise gate are changing the signal now.
    /// The unit reports one gain reduction for both; the input level tells
    /// which: below the gate's threshold it's the gate (when it's on).
    var dynamicsActivity: (compressing: Bool, gating: Bool) {
        guard !comp.bypass else { return (false, false) }
        let reduction = compParam(kDynamicsProcessorParam_CompressionAmount)
        let input = compParam(kDynamicsProcessorParam_InputAmplitude)
        let gateOn = compParam(kDynamicsProcessorParam_ExpansionRatio) > 1.01
        let belowGate = input < compParam(kDynamicsProcessorParam_ExpansionThreshold)
        return (reduction > 0.5 && !belowGate && compParam(kDynamicsProcessorParam_Threshold) < 0,
                gateOn && belowGate)
    }

    /// Separate readers for the faded pieces at trims, so they don't move the
    /// read position of the files the player is reading.
    private var readers: [Int: AVAudioFile] = [:]

    static let fadeSeconds = 0.015

    /// Schedules the timeline from `start` for `frames` frames; player time 0 is
    /// `start`. Nothing plays in the silences (trims), which fade in and out.
    func schedule(from start: AVAudioFramePosition, frames: AVAudioFramePosition, sampleRate: Double,
                  silences: [Range<AVAudioFramePosition>] = []) {
        player.stop()
        let stop = start + frames
        let fade = AVAudioFramePosition(Self.fadeSeconds * sampleRate)
        for (k, (file, c)) in clips.enumerated() {
            let lo = max(start, c.position), hi = min(stop, c.end)
            guard hi > lo else { continue }
            for piece in subtract(lo..<hi, silences) {
                let fadeIn = silences.contains { $0.upperBound == piece.lowerBound }
                let fadeOut = silences.contains { $0.lowerBound == piece.upperBound }
                var a = piece.lowerBound, b = piece.upperBound
                let f = min(fade, (b - a) / (fadeIn && fadeOut ? 2 : 1))
                if fadeIn && f > 0 { scheduleFaded(k, a..<a + f, up: true, start: start, sampleRate: sampleRate); a += f }
                let tail = fadeOut && f > 0 ? (b - f)..<b : nil
                if tail != nil { b -= f }
                if b > a {
                    player.scheduleSegment(file, startingFrame: c.offset + a - c.position,
                                           frameCount: AVAudioFrameCount(b - a),
                                           at: AVAudioTime(sampleTime: a - start, atRate: sampleRate))
                }
                if let tail { scheduleFaded(k, tail, up: false, start: start, sampleRate: sampleRate) }
            }
        }
    }

    /// A short piece of clip k, faded in or out, as a buffer.
    private func scheduleFaded(_ k: Int, _ r: Range<AVAudioFramePosition>, up: Bool,
                               start: AVAudioFramePosition, sampleRate: Double) {
        let c = clips[k].clip
        guard let file = readers[k] ?? (try? AVAudioFile(forReading: c.url)),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(r.count))
        else { return }
        readers[k] = file
        file.framePosition = c.offset + r.lowerBound - c.position
        guard (try? file.read(into: buf, frameCount: AVAudioFrameCount(r.count))) != nil,
              let data = buf.floatChannelData else { return }
        let n = Int(buf.frameLength)
        for ch in 0..<Int(buf.format.channelCount) {
            for i in 0..<n {
                let x = Float(i) / Float(max(1, n - 1))
                data[ch][i] *= up ? x : 1 - x
            }
        }
        player.scheduleBuffer(buf, at: AVAudioTime(sampleTime: r.lowerBound - start, atRate: sampleRate))
    }
}

/// A shared effect that tracks send to: a mixer bus feeding a reverb.
final class SendBus {
    let bus = AVAudioMixerNode()
    let reverb = AVAudioUnitReverb()
}

/// The mixing graph for a recording, built into an engine (realtime or offline):
/// each track's chain and the two shared effects feed the master bus, then a
/// peak limiter (so the mix never clips, in playback or export), then the
/// engine's main mixer, which carries the master level.
public final class MixGraph {
    public let engine: AVAudioEngine
    let tracks: [TrackChain]
    let masterBus = AVAudioMixerNode()
    let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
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
        let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        engine.attach(masterBus)
        engine.attach(limiter)
        engine.connect(masterBus, to: limiter, format: stereo)
        engine.connect(limiter, to: engine.mainMixerNode, format: stereo)
        let main = masterBus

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

    private var appliedRooms: [Int]?

    public var trackCount: Int { tracks.count }

    public func apply(_ mix: TrackMix, track i: Int) {
        let t = tracks[i]
        t.eq.globalGain = max(-96, min(24, mix.gainDB))
        let bands = mix.bands
        for k in t.eq.bands.indices {
            ParametricEQ.configure(t.eq.bands[k], k < bands.count ? bands[k] : nil)
        }

        let d = DynamicsSettings(mix)
        t.comp.bypass = d.bypassed
        t.setCompParam(kDynamicsProcessorParam_Threshold, d.threshold)
        t.setCompParam(kDynamicsProcessorParam_HeadRoom, d.headRoom)
        t.setCompParam(kDynamicsProcessorParam_AttackTime, d.attack)
        t.setCompParam(kDynamicsProcessorParam_ReleaseTime, d.release)
        t.setCompParam(kDynamicsProcessorParam_ExpansionRatio, d.gateRatio)
        t.setCompParam(kDynamicsProcessorParam_ExpansionThreshold, d.gateThreshold)
        t.setCompParam(6 /* master/overall gain */, d.makeUp)

        let on: Float = mix.mute ? 0 : 1
        for (node, level) in [(masterBus, Float(1)), (ambience.bus, mix.ambience), (reverb.bus, mix.reverb)] {
            if let d = t.fader.destination(forMixer: node, bus: i) {
                d.volume = on * max(0, min(1, level)); d.pan = mix.pan
            }
        }
    }

    public func apply(_ master: MasterMix) {
        // Only when a room changes: loading a preset empties the reverb, so
        // doing it on every change (each step of a slider's drag) silenced it.
        let rooms = [master.ambienceRoom, master.reverbRoom]
        if rooms != appliedRooms {
            appliedRooms = rooms
            for (send, room) in [(ambience, master.ambienceRoom), (reverb, master.reverbRoom)] {
                if let p = AVAudioUnitReverbPreset(rawValue: room) { send.reverb.loadFactoryPreset(p) }
                send.reverb.wetDryMix = 100
            }
        }
        engine.mainMixerNode.outputVolume = min(1, powf(10, master.gainDB / 20))
    }

    public func apply(_ mixes: [TrackMix], master: MasterMix) {
        apply(master)
        for (i, m) in mixes.enumerated() where i < tracks.count { apply(m, track: i) }
    }

    /// Per track: where it's silent (trimmed out of a song), in frames.
    var silences: [[Range<AVAudioFramePosition>]] = []

    /// Uses a plan's trims for scheduling from now on.
    public func setSilences(_ plan: MixPlan) { silences = plan.silenceFrames(sampleRate) }

    /// Schedules every track from `start` for `frames` frames (to the end if nil).
    func schedule(from start: AVAudioFramePosition, frames n: AVAudioFramePosition? = nil) {
        let n = n ?? max(0, frames - start)
        for (i, t) in tracks.enumerated() {
            t.schedule(from: start, frames: n, sampleRate: sampleRate, silences: i < silences.count ? silences[i] : [])
        }
    }
}
