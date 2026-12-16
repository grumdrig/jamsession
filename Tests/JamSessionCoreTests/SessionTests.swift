import AVFoundation
import Foundation
import Testing
@testable import JamSessionCore

@Test func sessionRoundTrips() throws {
    let d = try tempDir()
    let pkg = d.appending(path: "2026-12-05-practice.jamsession")
    var s = Session(name: "2026-12-05-practice", date: "2026-12-05")
    s.band = "jacks-and-aces"
    s.title = "Practice"
    var t = Session.Track(name: "bass", channel: 3, clips: [.init(file: "recording/AUDIO/MONO-003.flac")])
    t.mix.gainDB = -3; t.mix.reverb = 0.2
    s.tracks = [t]
    var song = Session.Song(name: "Red", start: 10, end: 200)
    song.share = false
    var st = Session.SongTrack(); st.gainDB = 2; st.end = 190
    song.tracks[t.id] = st
    s.songs = [song]
    s.created = Date(timeIntervalSince1970: 1_800_000_000)
    try SessionPackage.write(s, to: pkg)
    #expect(try SessionPackage.read(pkg) == s)
    let json = try String(contentsOf: pkg.appending(path: "session.json"), encoding: .utf8)
    #expect(json.contains("\"name_guessed\" : false"))
    #expect(json.contains("recording/AUDIO/MONO-003.flac"))   // slashes unescaped
}

@Test func sessionDefaultsMissingKeys() throws {
    let d = try tempDir()
    let json = """
    {"name": "s", "date": "2026-01-01",
     "tracks": [{"id": "t1", "name": "drums", "mix": {"gain_db": -2}}],
     "songs": [{"id": "abc", "name": "Red", "start": 1, "end": 2}]}
    """
    try json.write(to: d.appending(path: "session.json"), atomically: true, encoding: .utf8)
    let s = try SessionPackage.read(d)
    #expect(s.tracks[0].mix.gainDB == -2 && s.tracks[0].mix.ambience == 0)
    #expect(s.songs[0].fingerprint && s.songs[0].share && !s.songs[0].nameGuessed)
    #expect(s.master == MasterMix())
}

@Test func newerFormatIsRefused() throws {
    let d = try tempDir()
    try #"{"format": 99, "name": "s", "date": "2026-01-01"}"#
        .write(to: d.appending(path: "session.json"), atomically: true, encoding: .utf8)
    #expect(throws: JamError.self) { try SessionPackage.read(d) }
}

@Test func songIDsLookLikeSnowmounds() {
    let id = makeID(10)
    #expect(id.count == 10)
    #expect(id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    #expect(makeID(10) != id)
}

@Test func clipsArePlacedOnTheTimeline() throws {
    // Two parts on one track: 1 s of tone at 0, and another 1 s of tone at 2 s.
    let d = try tempDir()
    try makeWAV(d.appending(path: "a.wav"), seconds: 1)
    try makeWAV(d.appending(path: "b.wav"), seconds: 1)
    var s = Session(name: "s", date: "2026-01-01")
    s.tracks = [Session.Track(name: "t", clips: [.init(file: "a.wav"), .init(file: "b.wav", position: 2)])]
    let rec = try SessionPackage.recording(s, in: d)
    #expect(abs(rec.duration - 3) < 0.001)
    let out = d.appending(path: "out.wav")
    _ = try OfflineRenderer.render(rec, mixes: [TrackMix()], master: MasterMix(), from: 0.5, to: 3, output: out)
    let f = try AVAudioFile(forReading: out)
    let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try f.read(into: buf)
    func level(_ from: Double, _ to: Double) -> Float {
        let p = buf.floatChannelData![0]
        return (Int(from * 44100)..<Int(to * 44100)).reduce(0) { max($0, abs(p[$1])) }
    }
    #expect(level(0, 0.45) > 0.05)       // the end of a (0.5–1 s)
    #expect(level(0.55, 1.45) == 0)      // the gap (1–2 s)
    #expect(level(1.55, 2.45) > 0.05)    // b (2–3 s)
}
