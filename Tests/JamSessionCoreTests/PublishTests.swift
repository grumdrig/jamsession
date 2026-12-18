import AVFoundation
import Foundation
import Testing
@testable import JamSessionCore

@Test func takesAreNumbered() {
    #expect(Publisher.titles(["FAFO", "Red", "fafo "]) == ["FAFO (take 1)", "Red", "fafo (take 2)"])
    #expect(Publisher.safeFilename("AC/DC: what?") == "AC_DC_ what_")
}

@Test func albumJSONKeepsOtherEntries() {
    // musicbiz's test_album_json_keeps_other_entries.
    let config: [String: Any] = ["notes": "n", "songs": [["file": "../Other/Song.mp3", "track": 8],
                                                         ["file": "gone", "track": 2], "kept.mp3",
                                                         ["file": "01 Red", "track": 5]]]
    let files = ["01 Red.mp3": "a/2", "01 Wax.mp3": "a/1"]   // by name, Red would come first
    let new = Album.update(config, files: files, title: nil, existing: ["01 Red.mp3", "01 Wax.mp3", "kept.mp3"],
                           date: nil, folder: "", notes: nil)
    let expected: [Any] = [["file": "../Other/Song.mp3", "track": 8], "kept.mp3",
                           ["file": "01 Wax.mp3", "track": 1], ["file": "01 Red.mp3", "track": 2]]
    #expect((new["songs"] as! NSArray).isEqual(to: expected))
    func date(_ c: [String: Any], _ folder: String = "") -> String? {
        Album.update(c, files: [:], title: nil, existing: [], date: "2026-12-08", folder: folder, notes: nil)["date"] as? String
    }
    #expect(date([:]) == "2026-12-08")
    #expect(date(["date": "2027-01-01"]) == "2027-01-01")
    #expect(date(["date": "2026-01-01"]) == "2026-12-08")
    #expect(date(["date": "spring"]) == "spring")
    #expect(date([:], "2026-12-08 practice") == nil)
    #expect(date([:], "26-12-01") == "2026-12-08")
    #expect(date([:], "2027") == nil)
    #expect(Album.folderDate("2025_05_16 x") == "2025-01-01" && Album.folderDate("99-01-02") == "1999-01-02")
    #expect(Album.siteOrder(["10 B.mp3", "x.mp3", "2-01 C.mp3", "02 A.mp3"])
            == ["02 A.mp3", "10 B.mp3", "2-01 C.mp3", "x.mp3"])
}

/// A package with one track of `seconds` of sine, and songs at the given times.
func makePackage(_ dir: URL, songs: [(String, Double, Double)], seconds: Double = 6) throws -> (URL, Session) {
    let pkg = dir.appending(path: "2026-12-16.jamsession")
    let rec = pkg.appending(path: "recording/AUDIO")
    try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
    try makeWAV(rec.appending(path: "MONO-000.WAV"), seconds: seconds, amp: 0.3)
    var s = Session(name: "2026-12-16", date: "2026-12-16")
    s.band = "testband"
    s.tracks = [Session.Track(name: "t", clips: [Session.Clip(file: "recording/AUDIO/MONO-000.WAV")])]
    s.songs = songs.map { Session.Song(name: $0.0, start: $0.1, end: $0.2) }
    try SessionPackage.write(s, to: pkg)
    return (pkg, s)
}

@Test(.enabled(if: MP3.ffmpeg != nil)) func publishWritesTaggedMP3sAndReplacesThem() throws {
    let d = try tempDir()
    var (pkg, s) = try makePackage(d, songs: [("Red", 0, 2), ("Red", 2.5, 4), ("Wax", 4, 6)])
    s.songs[1].share = true
    s.notes = "loud"
    let folder = d.appending(path: "site/2026-12-16")
    // Another session's MP3 with a clashing name stays.
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let other = d.appending(path: "o.wav")
    try makeWAV(other, seconds: 0.5)
    try MP3.encode(other, to: folder.appending(path: "03 Wax.mp3"),
                   tags: [("title", "Wax"), (Publisher.sessionTag, "testband/2026-12-01")])

    var plan = try Publisher.plan(s, artist: "The Band", target: .album(folder))
    #expect(plan.items.map(\.filename) == ["01 Red (take 1).mp3", "02 Red (take 2).mp3", "03 Wax (2026-12-16).mp3"])
    #expect(plan.trash.isEmpty && plan.others == ["03 Wax.mp3": "testband/2026-12-01"])
    var trashed: [String] = []
    let out = try Publisher.run(plan, session: s, package: pkg, trash: {
        trashed.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0)
    }) { _ in }
    #expect(out.count == 3)
    let t = MP3.tags(folder.appending(path: "02 Red (take 2).mp3"))
    #expect(t["TIT2"] == "Red (take 2)" && t["TPE1"] == "The Band" && t["TALB"] == "2026-12-16")
    #expect(t["soundmound_id"] == s.songs[1].id && t[Publisher.sessionTag] == "testband/2026-12-16")
    #expect(try MP3.siteID(folder.appending(path: "02 Red (take 2).mp3")) == s.songs[1].id)
    let album = try Album.read(folder)
    #expect(album["notes"] as? String == "loud" && album["date"] == nil)   // the folder name has the date

    // Again, with the second song no longer shared and the first renamed.
    s.songs[1].share = false
    s.songs[0].name = "Blue"
    plan = try Publisher.plan(s, artist: "The Band", target: .album(folder))
    #expect(Set(plan.trash.map(\.lastPathComponent)) == ["01 Red (take 1).mp3", "02 Red (take 2).mp3", "03 Wax (2026-12-16).mp3"])
    #expect(plan.items.first?.replaces == "01 Red (take 1).mp3")
    _ = try Publisher.run(plan, session: s, package: pkg, trash: {
        trashed.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0)
    }) { _ in }
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mp3") }.sorted()
    #expect(names == ["01 Blue.mp3", "03 Wax (2026-12-16).mp3", "03 Wax.mp3"])
    #expect(MP3.tags(folder.appending(path: "01 Blue.mp3"))["soundmound_id"] == s.songs[0].id)
}

@Test(.enabled(if: MP3.ffmpeg != nil)) func publishTakesOverMusicbizIDs() throws {
    let d = try tempDir()
    let (pkg, s) = try makePackage(d, songs: [("Red", 0, 2)], seconds: 2)
    let folder = d.appending(path: "site/2026-12-16")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let w = d.appending(path: "o.wav")
    try makeWAV(w, seconds: 0.5)
    let old = folder.appending(path: "04 Red.mp3")
    try MP3.encode(w, to: old, tags: [("title", "Red"), (Publisher.musicbizTag, "testband/2026-12-16")])
    let oldID = try MP3.siteID(old)    // a hash of the file
    let plan = try Publisher.plan(s, artist: "B", target: .album(folder))
    #expect(plan.items[0].siteID == oldID && plan.adopted == [s.songs[0].id: oldID])
    #expect(plan.items[0].replaces == "04 Red.mp3" && plan.trash.map(\.lastPathComponent) == ["04 Red.mp3"])
    _ = try Publisher.run(plan, session: s, package: pkg, trash: { try FileManager.default.removeItem(at: $0) }) { _ in }
    #expect(MP3.tags(folder.appending(path: "01 Red.mp3"))["soundmound_id"] == oldID)
}

@Test(.enabled(if: MP3.ffmpeg != nil)) func albumRefusesUntaggedMP3s() throws {
    let d = try tempDir()
    let (_, s) = try makePackage(d, songs: [("Red", 0, 2)], seconds: 2)
    let folder = d.appending(path: "site/x")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let w = d.appending(path: "o.wav")
    try makeWAV(w, seconds: 0.5)
    try MP3.encode(w, to: folder.appending(path: "jam.mp3"), tags: [("title", "jam")])
    #expect(throws: JamError.self) { try Publisher.plan(s, artist: "B", target: .album(folder)) }
    #expect(try Publisher.plan(s, artist: "B", target: .folder(folder)).items.count == 1)
}

@Test func limiterKeepsTheMixUnderFullScale() throws {
    let d = try tempDir()
    try makeWAV(d.appending(path: "t.wav"), seconds: 1, amp: 0.9)
    let rec = try Recording(folder: d)
    var mix = TrackMix(); mix.gainDB = 12
    let out = d.appending(path: "r.wav")
    _ = try OfflineRenderer.render(rec, mixes: [mix], master: MasterMix(), from: 0, to: 1, output: out)
    #expect(try peak(out) <= 1.0)
}

@Test func loudnessMatchesTheStandard() throws {
    let d = try tempDir()
    // BS.1770: a 1 kHz sine in one channel at −20 dBFS peak measures −23 LUFS.
    let url = d.appending(path: "s.wav")
    try makeWAV(url, seconds: 3, freq: 1000, amp: 0.1, rate: 48000)
    #expect(abs(try LUFS.integrated(url) - -23.0) < 0.15)
    #expect(LUFS.gated(steps: [0, 0, 0, 0, 0]) == -.infinity)
}

@Test(.enabled(if: MP3.ffmpeg != nil)) func publishingMatchesLoudness() throws {
    let d = try tempDir()
    var (pkg, s) = try makePackage(d, songs: [("Quiet", 0, 3)], seconds: 3)
    s.tracks[0].mix.gainDB = -18
    let folder = d.appending(path: "out")
    for match in [true, false] {
        s.master.normalizeLoudness = match
        let plan = try Publisher.plan(s, artist: "B", target: .folder(folder))
        let out = try Publisher.run(plan, session: s, package: pkg, trash: { try FileManager.default.removeItem(at: $0) }) { _ in }
        let wav = d.appending(path: "decoded-\(match).wav")
        let p = Process()
        p.executableURL = MP3.ffmpeg
        p.arguments = ["-loglevel", "error", "-y", "-i", out.values.first!.path, wav.path]
        try p.run(); p.waitUntilExit()
        let lufs = try LUFS.integrated(wav)
        if match { #expect(abs(lufs - -14) < 0.5) } else { #expect(lufs < -25) }
        #expect(try peak(wav) < 0.95)
    }
}

@Test func folderNamesDropWhatFoldersCantHave() {
    #expect(Publisher.folderName("2025-10-31 cill: my/landlord?") == "2025-10-31 cill mylandlord")
    #expect(Publisher.folderName(" ?? ") == "untitled")
    var s = Session(name: "jacks-and-aces-2025-10-31", date: "2025-10-31")
    #expect(s.albumTitle == "jacks-and-aces-2025-10-31")
    s.title = "Room Mics"
    #expect(Publisher.albumFolder(s, in: URL(filePath: "/site")).lastPathComponent == "Room Mics")
    // album.json has the title only where the folder's name differs.
    #expect(Album.update(["title": "old"], files: [:], title: "Room Mics", existing: [], date: nil,
                         folder: "Room Mics", notes: nil)["title"] == nil)
    #expect(Album.update([:], files: [:], title: "A/B", existing: [], date: nil,
                         folder: "AB", notes: nil)["title"] as? String == "A/B")
}

@Test func oldSessionsTakeTheirFolderAsTitle() throws {
    let json = #"{"name": "x", "date": "2025-01-01", "destination": "2025-01-01 basement"}"#
    let s = try JSONDecoder().decode(Session.self, from: Data(json.utf8))
    #expect(s.title == "2025-01-01 basement" && s.destination == "2025-01-01 basement")
}

@Test(.enabled(if: MP3.ffmpeg != nil)) func aNewTitleMovesTheAlbum() throws {
    let d = try tempDir()
    var (pkg, s) = try makePackage(d, songs: [("Red", 0, 2)], seconds: 2)
    let root = d.appending(path: "site")
    s.title = "2026-12-16"
    var plan = try Publisher.plan(s, artist: "B", target: .album(Publisher.albumFolder(s, in: root)))
    var out = try Publisher.run(plan, session: s, package: pkg, trash: { try FileManager.default.removeItem(at: $0) }) { _ in }
    s.songs[0].published = Session.Published(path: out[s.songs[0].id]!.path, date: Date())
    s.destination = "2026-12-16"
    #expect(try Album.read(root.appending(path: "2026-12-16"))["title"] == nil)

    // Retitled: the MP3 moves to the new folder, and the emptied old one goes.
    s.title = "2026-12-16 loud: live"
    let folder = Publisher.albumFolder(s, in: root)
    #expect(folder.lastPathComponent == "2026-12-16 loud live")
    plan = try Publisher.plan(s, artist: "B", target: .album(folder))
    #expect(plan.earlierFolders.map(\.lastPathComponent) == ["2026-12-16"] && plan.trash.count == 1)
    out = try Publisher.run(plan, session: s, package: pkg, trash: { try FileManager.default.removeItem(at: $0) }) { _ in }
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "01 Red.mp3").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "2026-12-16").path))
    #expect(try Album.read(folder)["title"] as? String == "2026-12-16 loud: live")
}
