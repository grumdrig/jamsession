import AVFoundation
import Foundation
import Testing
@testable import JamSessionCore

func threeSongsWithTracks() -> Session {
    var s = Session(name: "t", date: "2026-12-16")
    s.tracks = [Session.Track(id: "a", name: "vocals"), Session.Track(id: "b", name: "bass")]
    s.songs = [Session.Song(name: "x", start: 10, end: 40), Session.Song(name: "y", start: 50, end: 80),
               Session.Song(name: "z", start: 90, end: 120)]
    return s
}

@Test func songSpansMeetHalfway() {
    let s = threeSongsWithTracks()
    #expect(s.songSpans(duration: 130) == [0..<45, 45..<85, 85..<130])
}

@Test func planGainsFollowTheSpans() {
    var s = threeSongsWithTracks()
    s.songs[1].tracks["b"] = { var t = Session.SongTrack(); t.gainDB = 3; return t }()
    let plan = s.mixPlan(duration: 130)
    var base = TrackMix(); base.gainDB = -6
    #expect(plan.mixes([base, base], at: 44).map(\.gainDB) == [-6, -6])
    #expect(plan.mixes([base, base], at: 46).map(\.gainDB) == [-6, -3])
    #expect(plan.mixes([base, base], at: 129).map(\.gainDB) == [-6, -6])
    #expect(plan.changes(from: 0, to: 130) == [45, 85])
    #expect(plan.changes(from: 50, to: 80) == [])
}

@Test func trimsBecomeSilences() {
    var s = threeSongsWithTracks()
    var t = Session.SongTrack(); t.start = 55; t.end = 200   // end past the song: no trim there
    s.songs[1].tracks["a"] = t
    #expect(s.trim(song: 1, track: "a") == 55...80)
    #expect(s.trim(song: 0, track: "a") == 10...40)
    let plan = s.mixPlan(duration: 130)
    #expect(plan.silences == [[50..<55], []])
}

@Test func subtractRanges() {
    #expect(subtract(0..<10, []) == [0..<10])
    #expect(subtract(0..<10, [2..<3, 5..<7]) == [0..<2, 3..<5, 7..<10])
    #expect(subtract(0..<10, [-5..<1, 9..<20]) == [1..<9])
    #expect(subtract(3..<4, [0..<10]) == [])
}

@Test func mergeKeepsTheSecondSongsEndTrims() {
    var s = threeSongsWithTracks()
    var t = Session.SongTrack(); t.end = 30; t.gainDB = 2
    s.songs[0].tracks["a"] = t
    var u = Session.SongTrack(); u.end = 70
    s.songs[1].tracks["b"] = u
    s.mergeWithNext(s.songs[0].id)
    #expect(s.songs[0].tracks["a"]?.end == nil && s.songs[0].tracks["a"]?.gainDB == 2)
    #expect(s.songs[0].tracks["b"]?.end == 70)
}

/// Level (peak) of a rendered WAV between two times.
func peak(_ url: URL, from a: Double, to b: Double) throws -> Float {
    let f = try AVAudioFile(forReading: url)
    let sr = f.fileFormat.sampleRate
    f.framePosition = AVAudioFramePosition(a * sr)
    let n = AVAudioFrameCount((b - a) * sr)
    let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!
    try f.read(into: buf, frameCount: n)
    var m: Float = 0
    for c in 0..<Int(buf.format.channelCount) {
        for i in 0..<Int(buf.frameLength) { m = max(m, abs(buf.floatChannelData![c][i])) }
    }
    return m
}

@Test func renderAppliesSongLevelsAndTrims() throws {
    let d = try tempDir()
    try makeWAV(d.appending(path: "t.wav"), seconds: 6, amp: 0.2)
    let rec = try Recording(folder: d)
    var s = Session(name: "t", date: "2026-12-16")
    s.tracks = [Session.Track(id: "a", name: "t")]
    s.songs = [Session.Song(name: "x", start: 0, end: 2), Session.Song(name: "y", start: 3, end: 6)]
    var t = Session.SongTrack(); t.gainDB = 6; t.end = 5
    s.songs[1].tracks["a"] = t
    var mix = TrackMix(); mix.pan = -1
    let out = d.appending(path: "r.wav")
    _ = try OfflineRenderer.render(rec, mixes: [mix], master: MasterMix(), plan: s.mixPlan(duration: 6),
                                   from: 0, to: 6, output: out)
    let first = try peak(out, from: 0.5, to: 2.4), second = try peak(out, from: 2.6, to: 4.9)
    #expect(abs(second / first - 2) < 0.1, "+6 dB in the second song, got \(second / first)")
    #expect(try peak(out, from: 5.02, to: 6) == 0, "trimmed out after 5 s")
}

@Test func balanceRules() {
    // The musicbiz test, with fixed "random" offsets.
    let names = ["vocals", "guitar", "keys1", "keys2", "drums overhead", "drum kick", "bass"]
    let usual: [Double] = [-20, -18, -22, -23, -15, -12, -80]    // bass: silent track
    let n = 13
    let loud = (0..<n).map { 3 * sin(Double($0) * 1.7) }        // some songs louder overall
    var lv = names.indices.map { t in (0..<n).map { s in usual[t] + loud[s] + 0.3 * sin(Double(t * 31 + s * 7)) } }
    lv[0][1] -= 6          // singer off the mic
    lv[0][3] -= 30         // instrumental: not singing
    lv[1][2] += 4          // guitar turned up
    lv[2][4] += 5; lv[3][4] += 5   // stereo pair moves together
    lv[0][5] -= 1          // under 1.5 dB: left alone
    lv[1][12] += 6         // unusable songs aren't balanced
    let usable = (0..<n).map { $0 != 12 }
    let adj = Balance.balance(levels: lv, names: names, usable: usable)
    #expect(abs(adj[0][1] - 6) <= 1)
    #expect(adj[0][3] == 0)
    #expect(abs(adj[1][2] + 4) <= 1)
    #expect(adj[2][4] == adj[3][4] && abs(adj[2][4] + 5) <= 1)
    #expect(adj[0][5] == 0)
    #expect(adj.allSatisfy { $0[12] == 0 } && adj[6].allSatisfy { $0 == 0 })
    #expect(adj.joined().filter { $0 != 0 }.count == 4)   // nothing else touched
    // The same as musicbiz's balance() gives for these levels.
    #expect(adj[0][1] == 5.8 && adj[1][2] == -4.1 && adj[2][4] == -4.9)
}

@Test func instrumentKeys() {
    #expect(Balance.instrument("keys1") == "keys")
    #expect(Balance.instrument("Mic L") == "mic")
    #expect(Balance.instrument("drum kick") == "drum kick")
    #expect(Balance.instrument("2") == "2")
}

@Test func loudnessOfASine() throws {
    let d = try tempDir()
    let url = d.appending(path: "t.wav")
    try makeWAV(url, seconds: 2.2, amp: 0.5)
    let l = try Loudness.compute(url)
    #expect(l.db.count == 4)
    #expect(abs(l.db[0] - 20 * log10f(0.5 / sqrtf(2))) < 0.2)   // RMS of a sine: amp/√2
}

@Test func trimEditsStayInTheSong() {
    var s = threeSongsWithTracks()
    let id = s.songs[1].id
    s.setTrim(song: id, track: "a", isStart: true, to: 30)
    #expect(s.songs[1].tracks["a"] == nil)                // at the edge: no trim
    s.setTrim(song: id, track: "a", isStart: true, to: 60)
    s.setTrim(song: id, track: "a", isStart: false, to: 55)
    #expect(s.trim(song: 1, track: "a") == 60...61)       // at least a second left
    s.setSongGain(song: id, track: "a", 2)
    s.resetTrims(song: id, track: "a")
    #expect(s.songs[1].tracks["a"]?.start == nil && s.songs[1].tracks["a"]?.gainDB == 2)
    s.setSongGain(song: id, track: "a", 0)
    #expect(s.songs[1].tracks.isEmpty)
}

@Test func songSettingsFollowTheSessionUntilChanged() {
    var s = threeSongsWithTracks()
    let id = s.songs[0].id
    s.tracks[0].mix.gainDB = -6
    s.tracks[0].mix.reverb = 0.2
    s.setSongValue(song: id, track: 0, \.gainDB, -3)      // the level: an offset of +3
    s.setSongValue(song: id, track: 0, \.ambience, 0.5)   // replaces the session's
    #expect(s.songs[0].tracks["a"]?.gainDB == 3)
    #expect(s.songOverrides(song: 0, track: 0, \.ambience) && !s.songOverrides(song: 0, track: 0, \.reverb))
    s.tracks[0].mix.gainDB = -10
    s.tracks[0].mix.reverb = 0.4
    s.tracks[0].mix.ambience = 0.1
    let m = s.mix(song: 0, track: 0)
    #expect(m.gainDB == -7 && m.reverb == 0.4 && m.ambience == 0.5)
    #expect(s.mix(song: 1, track: 0).ambience == 0.1)
    s.resetSongValue(song: id, track: 0, \.ambience)
    s.resetSongValue(song: id, track: 0, \.gainDB)
    #expect(s.songs[0].tracks.isEmpty)
    s.setSongMute(song: id, track: 1, true)
    #expect(s.mix(song: 0, track: 1).mute && !s.mix(song: 1, track: 1).mute)
    s.tracks[1].mix.mute = true
    s.setSongMute(song: id, track: 1, true)                 // same as the session: follows it again
    #expect(s.songs[0].tracks["b"] == nil)
}

@Test func songSettingsRoundTrip() throws {
    var s = threeSongsWithTracks()
    s.tracks[1].instrument = .drums
    s.setSongValue(song: s.songs[0].id, track: 0, \.highDB, 4)
    s.setSongMute(song: s.songs[0].id, track: 1, true)
    let back = try SessionPackage.decode(SessionPackage.encode(s))
    #expect(back == s)
    #expect(String(decoding: try SessionPackage.encode(s), as: UTF8.self).contains("\"gain_db\" : 4"))
}

@Test func instrumentGuesses() {
    #expect(Session.Instrument.guess("guitar eric") == .guitar)
    #expect(Session.Instrument.guess("Bass") == .bass)
    #expect(Session.Instrument.guess("drums overhead") == .drums)
    #expect(Session.Instrument.guess("drum kick") == .drums)
    #expect(Session.Instrument.guess("backing vocals") == .vocals)
    #expect(Session.Instrument.guess("keys1") == .keys)
    #expect(Session.Instrument.guess("MONO-003") == .other)
}

@Test func renderAppliesSongOverrides() throws {
    let d = try tempDir()
    try makeWAV(d.appending(path: "t.wav"), seconds: 4, amp: 0.2)
    let rec = try Recording(folder: d)
    var s = Session(name: "t", date: "2026-12-16")
    s.tracks = [Session.Track(id: "a", name: "t")]
    s.songs = [Session.Song(name: "x", start: 0, end: 2), Session.Song(name: "y", start: 2, end: 4)]
    s.setSongMute(song: s.songs[1].id, track: 0, true)
    let out = d.appending(path: "r.wav")
    _ = try OfflineRenderer.render(rec, mixes: s.tracks.map(\.mix), master: MasterMix(), plan: s.mixPlan(duration: 4),
                                   from: 0, to: 4, output: out)
    #expect(try peak(out, from: 0.2, to: 1.8) > 0.05)
    #expect(try peak(out, from: 2.05, to: 4) == 0, "muted in the second song")
}

@Test func noiseGateSilencesQuietTracks() throws {
    let d = try tempDir()
    func render(amp: Float, gate: Float) throws -> Float {
        let dir = d.appending(path: "a\(amp)g\(gate)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try makeWAV(dir.appending(path: "t.wav"), seconds: 3, amp: amp)
        var mix = TrackMix(); mix.gate = gate
        let out = dir.appending(path: "r.wav")
        _ = try OfflineRenderer.render(try Recording(folder: dir), mixes: [mix], master: MasterMix(),
                                       from: 0, to: 3, output: out)
        return try peak(out, from: 1, to: 2.9)
    }
    // -46 dBFS (hum, bleed): closed by a full gate.
    let quiet = try render(amp: 0.005, gate: 0), gated = try render(amp: 0.005, gate: 1)
    #expect(gated < quiet / 10, "quiet: \(quiet) → \(gated)")
    // -14 dBFS (playing): passes.
    let loud = try render(amp: 0.2, gate: 0), loudGated = try render(amp: 0.2, gate: 1)
    #expect(abs(loudGated / loud - 1) < 0.1, "loud: \(loud) → \(loudGated)")
}

@Test func songsFadeInAndOut() throws {
    let d = try tempDir()
    try makeWAV(d.appending(path: "t.wav"), seconds: 4, amp: 0.2)
    let out = d.appending(path: "r.wav")
    _ = try OfflineRenderer.render(try Recording(folder: d), mixes: [TrackMix()], master: MasterMix(),
                                   from: 0, to: 4, fadeIn: 1, fadeOut: 2, output: out)
    let full = try peak(out, from: 1.2, to: 1.8)
    #expect(try peak(out, from: 0, to: 0.1) < full * 0.15, "starts silent")
    #expect(abs(try peak(out, from: 0.45, to: 0.5) / full - 0.5) < 0.1, "halfway up at 0.5 s")
    #expect(abs(try peak(out, from: 3, to: 3.05) / full - 0.5) < 0.1, "halfway down 1 s from the end")
    #expect(try peak(out, from: 3.95, to: 4) < full * 0.05, "ends silent")
    // Old sessions get 1 s fades.
    let json = #"{"id": "x", "name": "n", "start": 0, "end": 10}"#
    let song = try JSONDecoder().decode(Session.Song.self, from: Data(json.utf8))
    #expect(song.fadeIn == 1 && song.fadeOut == 1)
}

@Test func stereoPairsLinkAndFollow() throws {
    var s = Session(name: "x", date: "2025-01-01")
    for n in ["mic L", "mic R", "bass"] { s.tracks.append(Session.Track(name: n)) }
    s.tracks[0].mix.highDB = -6; s.tracks[0].mix.pan = 0.3; s.tracks[1].mix.gainDB = 2
    s.link(0, 1)
    #expect(s.partner(0) == 1 && s.partner(1) == 0 && s.partner(2) == nil)
    #expect(s.tracks[1].mix.highDB == -6)
    // One level and a balance, on the upper half, that keep each half as it was (0 dB and +2 dB).
    #expect(s.tracks[0].mix.gainDB == 2 && s.tracks[1].mix.gainDB == 0 && s.tracks[0].mix.pan > 0)
    var played = s.mixPlan(duration: 10).resolved(s.tracks.map(\.mix))
    #expect(abs(played[0].gainDB) < 0.01 && abs(played[1].gainDB - 2) < 0.01)
    #expect(played[0].pan == -1 && played[1].pan == 1)
    // Balanced all the way right, the left half is silent; in the middle, both at the level.
    s.tracks[0].mix.pan = 1
    played = s.mixPlan(duration: 10).resolved(s.tracks.map(\.mix))
    #expect(played[0].gainDB <= -90 && played[1].gainDB == 2)
    s.tracks[0].mix.pan = 0
    played = s.mixPlan(duration: 10).resolved(s.tracks.map(\.mix))
    #expect(played[0].gainDB == 2 && played[1].gainDB == 2)
    #expect(Session.linkedSetting(\.highDB) && !Session.linkedSetting(\.gainDB) && !Session.linkedSetting(\.pan))
    // Saved in a band mix, and linked again when it's applied.
    var t = Session(name: "y", date: "2025-01-02")
    for n in ["bass", "mic L", "mic R"] { t.tracks.append(Session.Track(name: n)) }
    t.apply(s.bandMix)
    #expect(t.tracks.map(\.name) == ["mic L", "mic R", "bass"] && t.partner(0) == 1)
    let data = try JSONEncoder().encode(s)
    #expect(try JSONDecoder().decode(Session.self, from: data).partner(1) == 0)
    s.tracks[0].mix.pan = 0.5   // unlinked, each keeps its level in the pair
    s.unlink(1)
    #expect(s.partner(0) == nil && s.tracks[0].link == nil)
    #expect(abs(s.tracks[0].mix.gainDB - (2 + 20 * log10(0.5))) < 0.01 && s.tracks[1].mix.gainDB == 2)
    #expect(s.tracks[0].mix.pan == -1 && s.tracks[1].mix.pan == 1)
}

@Test func oldStereoPairsKeepTheirLevels() throws {
    // Saved with each half's level (and a song turning one half up): one level and a balance now.
    let json = """
    {"name": "x", "date": "2025-01-01",
     "tracks": [{"id": "a", "name": "keys L", "link": "b", "mix": {"gain_db": -3, "pan": -1}},
                {"id": "c", "name": "bass"},
                {"id": "b", "name": "keys R", "link": "a", "mix": {"gain_db": 1, "pan": 1}}],
     "songs": [{"id": "s0", "name": "A", "start": 0, "end": 10, "tracks": {"a": {"gain_db": 4}}}]}
    """
    let s = try SessionPackage.decode(Data(json.utf8))
    #expect(s.tracks.map(\.name) == ["keys L", "keys R", "bass"] && s.partner(0) == 1)
    let base = s.mixPlan(duration: 20).resolved(s.tracks.map(\.mix))
    #expect(abs(base[0].gainDB + 3) < 0.01 && abs(base[1].gainDB - 1) < 0.01)
    // The song's offsets (+4 dB and none) become one, between them, under the session's balance.
    #expect(s.songs[0].tracks["a"]?.gainDB == 2 && s.songs[0].tracks["a"]?.pan == nil && s.songs[0].tracks["b"] == nil)
    let song = s.mixPlan(duration: 20).mixes(s.tracks.map(\.mix), at: 5)
    #expect(abs(song[0].gainDB + 1) < 0.01 && abs(song[1].gainDB - 3) < 0.01)
    #expect(try SessionPackage.decode(SessionPackage.encode(s)) == s)
}

@Test func songsCanHaveTheirOwnEightBandEQ() throws {
    var s = threeSongsWithTracks()
    s.tracks[0].mix.lowDB = 4
    var bands = ParametricEQ.defaults
    bands[3].gainDB = 6
    let y = s.songs[1].id
    bands[2].gainDB = 4
    s.setSongEQBands(song: y, track: 0, bands)
    #expect(s.mix(song: 1, track: 0).bands == bands && s.mix(song: 1, track: 0).lowDB == 4)
    #expect(s.mix(song: 0, track: 0).bands[3].gainDB == 0)
    // A knob in a song: its band in the song's EQ, overriding just that knob.
    s.setSongValue(song: y, track: 0, \.midDB, -3)
    #expect(s.mix(song: 1, track: 0).midDB == -3 && s.mix(song: 1, track: 0).bands[3].gainDB == 6)
    #expect(s.songOverrides(song: 1, track: 0, \.midDB) && !s.songOverrides(song: 1, track: 0, \.lowDB))
    s.resetSongValue(song: y, track: 0, \.midDB)
    #expect(s.mix(song: 1, track: 0).bands == bands)
    // Saved and read back.
    let back = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(s))
    #expect(back.songs[1].tracks["a"] == s.songs[1].tracks["a"])
    // The same as the session's: following it again.
    s.resetSongEQ(song: y, track: 0)
    #expect(s.songs[1].tracks["a"] == nil)
}
