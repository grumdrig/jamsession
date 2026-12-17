import Foundation
import Testing
@testable import JamSessionCore

let sampleRPP = """
<REAPER_PROJECT 0.1 "7.0"
  <TRACK {A}
    NAME "guitar jackie"
    VOLPAN 0.5 0.26 -1 -1 1
    MUTESOLO 0 0 0
    <FXCHAIN
      NAME "not the track's"
      VOLPAN 9 9
    >
  >
  <TRACK {B}
    NAME vocals
    VOLPAN 0 -0.2 -1 -1 1
    MUTESOLO 1 0 0
  >
  <TRACK {C}
    NAME ambiance
    VOLPAN 1 0 -1 -1 1
    AUXRECV 0 0 0.31622776601684 0 0 0 0 0 0 -1:U 0 -1 ""
  >
  <TRACK {D}
    NAME reverb
    AUXRECV 1 0 0.1122018454302 0 0 0 0 0 0 -1:U 0 -1 ""
  >
>
"""

@Test func reaperTemplatesConvert() {
    let m = BandMix.fromReaper(sampleRPP)
    #expect(m.tracks.map(\.name) == ["guitar jackie", "vocals"])
    #expect(abs(m.tracks[0].mix.gainDB - -6.02) < 0.01)
    #expect(m.tracks[0].mix.pan == 0.26 && !m.tracks[0].mix.mute)
    #expect(abs(m.tracks[0].mix.ambience - 0.316) < 0.001 && m.tracks[0].mix.reverb == 0)
    #expect(m.tracks[1].mix.gainDB == -36 && m.tracks[1].mix.mute)
    #expect(abs(m.tracks[1].mix.reverb - 0.112) < 0.001)
}

@Test func bandMixesApplyByChannelThenName() throws {
    var s = Session(name: "s", date: "2026-12-17")
    s.tracks = [Session.Track(name: "Vocals", channel: 4), Session.Track(name: "gtr", channel: 0),
                Session.Track(name: "extra", channel: 9)]
    var band = BandMix()
    var loud = TrackMix(); loud.gainDB = 3
    var quiet = TrackMix(); quiet.gainDB = -5
    band.tracks = [.init(channel: 0, name: "guitar jackie", instrument: .guitar, mix: loud),
                   .init(channel: nil, name: "vocals", instrument: nil, mix: quiet)]
    band.master.gainDB = -2
    #expect(s.apply(band) == 2)
    #expect(s.tracks.map(\.name) == ["gtr", "Vocals", "extra"])   // the band's order, names kept
    #expect(s.tracks[0].mix.gainDB == 3 && s.tracks[0].instrument == .guitar)
    #expect(s.tracks[1].mix.gainDB == -5 && s.tracks[2].mix == TrackMix())
    #expect(s.master.gainDB == -2)

    // Saved, it loads back ahead of the REAPER template.
    let lib = try tempDir()
    let folder = lib.appending(path: "bands/b")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try sampleRPP.write(to: folder.appending(path: "template.RPP"), atomically: true, encoding: .utf8)
    let (fromRPP, src1) = try #require(try BandMix.load(band: "b", setup: nil, library: lib))
    #expect(src1 == .reaper(folder.appending(path: "template.RPP")) && fromRPP.tracks.count == 2)
    _ = try s.bandMix.save(in: folder)
    let (saved, src2) = try #require(try BandMix.load(band: "b", setup: nil, library: lib))
    #expect(src2 == .saved(folder.appending(path: "mix.json")))
    #expect(saved.tracks.map(\.name) == ["gtr", "Vocals", "extra"] && saved.saved != nil)
    #expect(try BandMix.load(band: "nope", setup: nil, library: lib) == nil)
    #expect(throws: JamError.self) { try s.bandMix.save(in: lib.appending(path: "bands/nope")) }
}
