import AVFoundation
@testable import JamSessionCore
import Testing

/// Plays a sine (from a source node: deterministic offline) through an EQ unit; its gain in dB.
private func measuredGain(_ bands: [EQBand], at f: Double, rate: Double = 48000) throws -> Double {
    let engine = AVAudioEngine()
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    final class Phase: @unchecked Sendable { var n = 0 }
    let phase = Phase(), amp = 0.25
    let source = AVAudioSourceNode(format: fmt) { _, _, count, list in
        let out = UnsafeMutableAudioBufferListPointer(list)[0].mData!.assumingMemoryBound(to: Float.self)
        for i in 0..<Int(count) { out[i] = Float(amp * sin(2 * Double.pi * f * Double(phase.n + i) / rate)) }
        phase.n += Int(count)
        return noErr
    }
    let eq = AVAudioUnitEQ(numberOfBands: bands.count)
    for (b, band) in zip(eq.bands, bands) { ParametricEQ.configure(b, band) }
    engine.attach(source); engine.attach(eq)
    engine.connect(source, to: eq, format: fmt)
    engine.connect(eq, to: engine.mainMixerNode, format: fmt)
    try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
    try engine.start()
    let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096)!
    var sum = 0.0, count = 0
    for block in 0..<12 {   // half a second to settle, then half a second measured
        _ = try engine.renderOffline(4096, to: out)
        guard block >= 6 else { continue }
        for i in 0..<Int(out.frameLength) { let y = Double(out.floatChannelData![0][i]); sum += y * y }
        count += Int(out.frameLength)
    }
    engine.stop()
    return 10 * log10(sum / Double(count) / (amp * amp / 2))
}

@Test func drawnCurveMatchesTheEQUnit() throws {
    let bands = [EQBand(.lowShelf, 120, gainDB: 6), EQBand(.bell, 4000, gainDB: -12, width: 0.5),
                 EQBand(.highCut, 12000), EQBand(.lowCut, 40)]
    for f in [50.0, 120, 400, 2000, 3400, 4000, 4800, 8000, 14000] {
        let measured = try measuredGain(bands, at: f)
        let drawn = ParametricEQ.response(bands, at: f)
        #expect(abs(measured - drawn) < 1, "at \(f) Hz: the unit \(measured) dB, drawn \(drawn) dB")
    }
}

@Test func spectrumReadsAFullScaleSineAsZeroDB() throws {
    let s = Spectrum(), rate = 48000.0
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 16384)!
    buf.frameLength = 16384
    for i in 0..<16384 { buf.floatChannelData![0][i] = Float(sin(2 * Double.pi * 1000 * Double(i) / rate)) }
    s.add(buf, side: 0)
    let pre = s.snapshot().pre
    let k = (0..<Spectrum.bins).min { abs(Spectrum.frequency($0) - 1000) < abs(Spectrum.frequency($1) - 1000) }!
    #expect(abs(pre[k]) < 1.5, "1 kHz bin: \(pre[k]) dB")
    #expect(pre[10] < -60 && s.snapshot().post.allSatisfy { $0 == Spectrum.floorDB })
}

@Test func eqIsSavedOnlyOnceUsed() throws {
    var m = TrackMix()
    #expect(!String(decoding: try JSONEncoder().encode(m), as: UTF8.self).contains("eq_bands"))
    m.bands[4].gainDB = -9
    #expect(m.midDB == -9)                                 // the knobs are bands 3, 5 and 7
    m.highDB = 3
    #expect(m.bands[6].gainDB == 3)
    let back = try JSONDecoder().decode(TrackMix.self, from: try JSONEncoder().encode(m))
    #expect(back == m && back.bands[4].gainDB == -9)
    m.bands = ParametricEQ.defaults
    #expect(m.eqBands == nil)
}

@Test func oldThreeBandEQsSoundTheSame() throws {
    // Saved with the separate 3-band EQ: the session's knobs; a song with the 8-band EQ on; a song turning a knob.
    let bands = try String(decoding: JSONEncoder().encode([EQBand(.bell, 300, gainDB: 5)] + ParametricEQ.defaults.dropFirst()), as: UTF8.self)
    let json = """
    {"name": "x", "date": "2025-01-01",
     "tracks": [{"id": "a", "name": "gtr", "mix": {"low_db": 3, "mid_db": 0, "high_db": -2}}],
     "songs": [{"id": "s0", "name": "A", "start": 0, "end": 10},
               {"id": "s1", "name": "B", "start": 10, "end": 20, "tracks": {"a": {"advanced_eq": true, "eq_bands": \(bands)}}},
               {"id": "s2", "name": "C", "start": 20, "end": 30, "tracks": {"a": {"mid_db": 4}}}]}
    """
    let s = try SessionPackage.decode(Data(json.utf8))
    let m = s.tracks[0].mix
    #expect(m.bands[2] == EQBand(.lowShelf, 120, gainDB: 3) && m.bands[6] == EQBand(.highShelf, 6000, gainDB: -2))
    #expect(m.bands[4] == ParametricEQ.defaults[4] && m.lowDB == 3 && m.highDB == -2)
    #expect(s.mix(song: 0, track: 0).bands == m.bands && s.songs[0].tracks["a"] == nil)
    #expect(s.mix(song: 1, track: 0).bands[0].gainDB == 5 && s.mix(song: 1, track: 0).lowDB == 0)
    #expect(s.mix(song: 2, track: 0).bands[4] == EQBand(.bell, 1000, gainDB: 4, width: 1.5))
    #expect(s.mix(song: 2, track: 0).lowDB == 3)
    let saved = String(decoding: try SessionPackage.encode(s), as: UTF8.self)
    #expect(!saved.contains("low_db") && !saved.contains("advanced_eq"))
    #expect(try SessionPackage.decode(SessionPackage.encode(s)) == s)
}

@Test func spectrumSeesHighFrequencies() throws {
    let rate = 48000.0
    let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    for f in [5000.0, 10000, 15000] {
        let s = Spectrum()
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 16384)!
        buf.frameLength = 16384
        for i in 0..<16384 { buf.floatChannelData![0][i] = Float(0.1 * sin(2 * Double.pi * f * Double(i) / rate)) }
        s.add(buf, side: 0)
        let pre = s.snapshot().pre
        let k = (0..<Spectrum.bins).min { abs(Spectrum.frequency($0) - f) < abs(Spectrum.frequency($1) - f) }!
        #expect(abs(pre[k] + 20) < 1.5, "\(f) Hz bin: \(pre[k]) dB")
    }
}

@Test func compressionIsLikeGarageBands() {
    func knob(_ a: Float) -> DynamicsSettings {
        var m = TrackMix(); m.compression = a; m.makeUpDB = DynamicsSettings.makeUp(for: a); return DynamicsSettings(m)
    }
    let off = knob(0), half = knob(0.5), full = knob(1)
    #expect(off.bypassed && off.makeUp == 0)
    #expect(half.threshold == -20 && abs(half.makeUp - 1) < 0.001)
    #expect(full.threshold == -40 && abs(full.makeUp - 6) < 0.001)
    #expect(full.attack == 0.023 && abs(full.headRoom - 36.5) < 0.1)
}

@Test func compressorDetailsAreSettings() throws {
    // The head room for a ratio, from the measured fit.
    #expect(abs(DynamicsSettings.headRoom(ratio: 1.8, threshold: -20) - 20.7) < 0.1)
    #expect(abs(DynamicsSettings.headRoom(ratio: 4, threshold: -40) - 14.7) < 0.1)
    #expect(DynamicsSettings.headRoom(ratio: 1.2, threshold: -40) == 40)   // the unit's most
    // Make-up gain saved before it was a setting: the knob's, in the session and in songs.
    let old = #"{"tracks": {"a": {"compression": 0.5}}, "id": "x", "name": "x", "start": 0, "end": 10}"#
    let song = try JSONDecoder().decode(Session.Song.self, from: Data(old.utf8))
    #expect(abs((song.tracks["a"]?.makeUpDB ?? 0) - 1) < 0.001)
    let mix = try JSONDecoder().decode(TrackMix.self, from: Data(#"{"compression": 1}"#.utf8))
    #expect(abs(mix.makeUpDB - 6) < 0.001 && mix.ratio == 1.8 && mix.attackMS == 23)
}
