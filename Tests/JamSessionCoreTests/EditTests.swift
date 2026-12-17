import Foundation
import Testing
@testable import JamSessionCore

func threeSongs() -> Session {
    var s = Session(name: "s", date: "2026-01-01")
    s.songs = [Session.Song(name: "A", start: 10, end: 100),
               Session.Song(name: "B", start: 120, end: 200),
               Session.Song(name: "untitled 3", start: 300, end: 400)]
    return s
}

@Test func edgesStayBetweenNeighbours() {
    var s = threeSongs()
    let b = s.songs[1].id
    s.setSong(b, start: 50, end: 250, duration: 1000)
    #expect(s.songs[1].start == 100 && s.songs[1].end == 250)
    s.setSong(b, start: 100, end: 900, duration: 1000)
    #expect(s.songs[1].end == 300)
    s.setSong(b, start: 299.5, end: 300, duration: 1000)   // start moved too far: keep 1 s
    #expect(s.songs[1].start == 299 && s.songs[1].end == 300)
}

@Test func addSongFillsTheGap() {
    var s = threeSongs()
    #expect(s.addSong(start: 120, end: 180, duration: 1000) == nil)   // inside B: refused
    let id2 = s.addSong(start: 190, end: 350, duration: 1000)!     // starts inside B: the free part
    #expect(s.songs.map(\.name) == ["A", "B", "untitled 4", "untitled 3"])
    let new = s.songs[s.songIndex(id2)!]
    #expect(new.start == 200 && new.end == 300)
    let short = s.addSong(start: 400, end: 400.5, duration: 1000)
    #expect(short == nil)   // too short
    let last = s.addSong(start: 900, end: 1200, duration: 1000)
    #expect(last != nil)
    #expect(s.songs.last!.end == 1000)
}

@Test func splitAndMerge() {
    var s = threeSongs()
    let a = s.songs[0].id
    var st = Session.SongTrack(); st.gainDB = 3
    s.songs[0].tracks["t"] = st
    let second = s.splitSong(a, at: 60)!
    #expect(s.songs.count == 4)
    #expect(s.songs[0].end == 60 && s.songs[1].start == 60 && s.songs[1].end == 100)
    #expect(s.songs[1].id == second && s.songs[1].name == "untitled 4")
    #expect(s.songs[1].tracks["t"]?.gainDB == 3)
    let tooShort = s.splitSong(a, at: 59.5)
    #expect(tooShort == nil)   // would leave half a second
    let merged = s.mergeWithNext(a)
    #expect(merged)
    #expect(s.songs.count == 3 && s.songs[0].end == 100 && s.songs[0].name == "A")
    let mergedLast = s.mergeWithNext(s.songs[2].id)
    #expect(!mergedLast)
    s.deleteSong(a)
    #expect(s.songs.map(\.name) == ["B", "untitled 3"])
}

@Test func peaksCoverTheFile() throws {
    let d = try tempDir()
    let wav = d.appending(path: "t.wav")
    try makeWAV(wav, seconds: 3, amp: 0.5)
    let p = try Peaks.compute(wav)
    #expect(p.count == 300)
    #expect(abs(p.duration - 3) < 0.02)
    let a = p.maxAmplitude(from: 1, to: 1.5)
    #expect(a > 0.45 && a < 0.53)
    #expect(abs(p.maxAmplitude(from: 0, to: 3) - a) < 0.03)     // coarse levels agree
    #expect(p.maxAmplitude(from: 5, to: 6) == 0)
    let back = Peaks.read({ let u = d.appending(path: "p"); try! p.data().write(to: u); return u }())!
    #expect(back.count == p.count && back.maxAmplitude(from: 1, to: 1.5) == a)
}
