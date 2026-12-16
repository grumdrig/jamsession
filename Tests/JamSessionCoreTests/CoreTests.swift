import AVFoundation
import Foundation
import Testing
@testable import JamSessionCore

/// Writes a mono 16-bit WAV of a sine wave (plus a little noise, so FLAC has work to do).
func makeWAV(_ url: URL, seconds: Double = 2, freq: Double = 440, amp: Float = 0.25,
             rate: Double = 44100) throws {
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ], commonFormat: .pcmFormatInt16, interleaved: false)
    let n = AVAudioFrameCount(seconds * rate)
    let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n)!
    buf.frameLength = n
    let p = buf.int16ChannelData![0]
    for i in 0..<Int(n) {
        let v = amp * Float(sin(2 * .pi * freq * Double(i) / rate)) + Float.random(in: -0.01...0.01)
        p[i] = Int16(v * 32767)
    }
    try file.write(from: buf)
}

func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appending(path: "jamtest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

func peak(_ url: URL) throws -> Float {
    let f = try AVAudioFile(forReading: url)
    let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try f.read(into: buf)
    var m: Float = 0
    for c in 0..<Int(buf.format.channelCount) {
        for i in 0..<Int(buf.frameLength) { m = max(m, abs(buf.floatChannelData![c][i])) }
    }
    return m
}

@Test func flacIsLossless() throws {
    let d = try tempDir()
    let wav = d.appending(path: "MONO-000.WAV"), flac = d.appending(path: "MONO-000.flac")
    try makeWAV(wav)
    try FLAC.encode(wav, to: flac)
    #expect(try FLAC.samplesEqual(wav, flac))
    let f = try AVAudioFile(forReading: flac)
    #expect(f.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatFLAC)
    #expect(f.length == 88200)
}

@Test func samplesEqualNoticesDifferences() throws {
    let d = try tempDir()
    let a = d.appending(path: "a.wav"), b = d.appending(path: "b.wav")
    try makeWAV(a, freq: 440)
    try makeWAV(b, freq: 441)
    #expect(try !FLAC.samplesEqual(a, b))
}

@Test func recordingFindsAudioFolder() throws {
    let d = try tempDir()
    let audio = d.appending(path: "AUDIO")
    try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
    try makeWAV(audio.appending(path: "MONO-001.WAV"), seconds: 1)
    try makeWAV(audio.appending(path: "MONO-000.WAV"), seconds: 2)
    let rec = try Recording(folder: d)
    #expect(rec.tracks.map(\.name) == ["MONO-000", "MONO-001"])
    #expect(rec.frames == 88200)
}

@Test func offlineRenderLengthAndGain() throws {
    let d = try tempDir()
    try makeWAV(d.appending(path: "t.wav"), seconds: 3, amp: 0.2)
    let rec = try Recording(folder: d)
    let out0 = d.appending(path: "flat.wav"), out6 = d.appending(path: "plus6.wav")
    var mix = TrackMix()
    mix.pan = -1   // hard left: the left channel gets the whole signal
    _ = try OfflineRenderer.render(rec, mixes: [mix], master: MasterMix(), from: 0.5, to: 2.5, output: out0)
    mix.gainDB = 6
    let s = try OfflineRenderer.render(rec, mixes: [mix], master: MasterMix(), from: 0.5, to: 2.5, output: out6)
    #expect(try AVAudioFile(forReading: out6).length == 88200)
    #expect(abs(s.seconds - 2) < 0.001)
    let ratio = try peak(out6) / peak(out0)
    #expect(abs(ratio - 2) < 0.1, "+6 dB should double the level, got \(ratio)")
}

@Test func muteSilences() throws {
    let d = try tempDir()
    try makeWAV(d.appending(path: "t.wav"), seconds: 1)
    let rec = try Recording(folder: d)
    var mix = TrackMix(); mix.mute = true; mix.ambience = 1
    let out = d.appending(path: "m.wav")
    _ = try OfflineRenderer.render(rec, mixes: [mix], master: MasterMix(), from: 0, to: 1, output: out)
    #expect(try peak(out) == 0)
}
