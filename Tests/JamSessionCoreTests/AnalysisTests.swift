import Foundation
import Testing
@testable import JamSessionCore

@Test func npzRoundTrips() throws {
    let url = try tempDir().appending(path: "x.npz")
    let chroma: [Float] = (0..<24).map { Float($0) / 24 }
    try NPZ.write([("name", .string("Summer’s Lie")), ("group", .string("")), ("chroma", .floats(chroma, shape: [12, 2]))], to: url)
    let z = try NPZ.read(url)
    #expect(z["name"] == .string("Summer’s Lie") && z["group"] == .string(""))
    guard case .floats(let f, let shape)? = z["chroma"] else { Issue.record("no chroma"); return }
    #expect(shape == [12, 2])
    #expect(zip(f, chroma).allSatisfy { abs($0 - $1) < 0.001 })
    #expect(NPZ.crc32(Data("123456789".utf8)) == 0xCBF43926)
}

@Test func namesAreCanonical() {
    let r = NameRules(aliases: ["W n W": "Wax and Wane", "Circle": "Red"])
    #expect(r.canonical("W n W (take 2)") == "Wax and Wane" && r.canonical("w-n-w") == "Wax and Wane")
    #expect(r.canonical("Circle") == "Red")
    #expect(r.canonical("untitled 4") == nil && r.canonical("(jam)") == nil)
    #expect(r.canonical("Summer's Lie (reprise)") == "Summer's Lie")
    #expect(NameRules.songKey("Summer's Lie") == NameRules.songKey("summers lie"))
}

@Test func detectionFindsSongsBetweenTalking() {
    // 10 min of envelope: a song from 60 s to 240 s and another from 300 s to
    // 500 s on both rhythm tracks; quiet talking elsewhere.
    var p = DetectParams()
    p.extendMaxS = 0
    let n = 1200
    func env(_ loud: Float) -> [Float] {
        (0..<n).map { i in
            let t = Double(i) * 0.5
            return (60..<240).contains(t) || (300..<500).contains(t) ? loud : -60
        }
    }
    let songs = Detect.findSongs([env(-12), env(-18)], p, duration: 600)
    #expect(songs.count == 2)
    // The 4 s smoothing blurs edges by up to 2 s; then 2 s / 3 s padding.
    #expect(abs(songs[0].start - 58) <= 2.5 && abs(songs[0].end - 243) <= 2.5)
    #expect(abs(songs[1].start - 298) <= 2.5 && abs(songs[1].end - 503) <= 2.5)
    #expect(Detect.percentile([1, 2, 3, 4], 75) == 3.25)
    #expect(Detect.movingAverage([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0], 8).map { $0 > 0 } ==
            [false, false, true, true, true, true, true, true, true, true, false, false])   // as numpy's "same"
}

@Test func chromaHearsThePitch() {
    // An A (440 Hz) at 11025 Hz: pitch class 9 dominates.
    let x = (0..<(11025 * 4)).map { Float(sin(2 * .pi * 440 * Double($0) / 11025)) }
    let c = Soundprint.chroma(x)
    #expect(c.columns == 4)
    let col = Array(c.values[0..<12])
    #expect(col.firstIndex(of: col.max()!) == 9)
    // A soundprint matches itself at no cost, and not a different one.
    let y = (0..<(11025 * 30)).map { i in Float(sin(2 * .pi * (i < 11025 * 15 ? 262 : 392) * Double(i) / 11025)) }
    let z = (0..<(11025 * 30)).map { i in Float(sin(2 * .pi * (i < 11025 * 15 ? 330 : 294) * Double(i) / 11025)) }
    let py = Soundprint.chroma(y).prepared(), pz = Soundprint.chroma(z).prepared()
    #expect(Soundprint.dtwCost(py, py) < 0.001)
    #expect(Soundprint.dtwCost(py, pz) > 0.3)
}

@Test func libraryLearnsAndGuesses() throws {
    let dir = try tempDir()
    let lib = SongLibrary(folder: dir, rules: NameRules(aliases: [:]))
    func print(_ notes: [Double]) -> Soundprint {
        let per = 11025 * 6
        return Soundprint.chroma((0..<(per * notes.count)).map { i in Float(sin(2 * .pi * notes[i / per] * Double(i) / 11025)) })
    }
    let a = print([262, 330, 392, 330]), b = print([294, 349, 440, 523])
    #expect(try lib.add(name: "Song A", source: "s@1.00", print: a, group: "session:x"))
    #expect(try lib.add(name: "Song B", source: "s@2.00", print: b, group: "session:x"))
    #expect(try !lib.add(name: "untitled 3", source: "s@3.00", print: b, group: "session:x"))
    #expect(lib.songs() == ["Song A": 1, "Song B": 1])
    let g = lib.guess(a)
    #expect(g.name == "Song A" && g.level == "confident")
    #expect(lib.ranked(a, excludeGroup: "session:x").isEmpty)
    #expect(lib.removeGroup("session:x") == 2)
    try lib.pruneIndex()
    #expect(lib.songs().isEmpty)
}

@Test func r16ProjectFilesAndNames() throws {
    let root = try tempDir().appending(path: "PROJ003 oct 6 2025")
    try FileManager.default.createDirectory(at: root.appending(path: "AUDIO"), withIntermediateDirectories: true)
    var prj = Data("ZOOM R-16".utf8) + Data(count: 0x4A8 + 256 - 9)
    prj.replaceSubrange(0x34..<0x3A, with: Data("PRJ003".utf8))
    prj.replaceSubrange(0x4A8..<(0x4A8 + 12), with: Data("MONO-001.WAV".utf8))   // track 1
    prj.replaceSubrange((0x4A8 + 16)..<(0x4A8 + 28), with: Data("MONO-000.WAV".utf8))  // track 2
    try prj.write(to: root.appending(path: "PRJDATA.ZDT"))
    try makeWAV(root.appending(path: "AUDIO/MONO-000.WAV"), seconds: 1)
    try makeWAV(root.appending(path: "AUDIO/MONO-001.WAV"), seconds: 2)
    let p = try R16Project.load(root)
    #expect(p.name == "PRJ003" && p.trackFiles == [1: "MONO-001.WAV", 2: "MONO-000.WAV"])
    #expect(p.files[0]?.lastPathComponent == "MONO-001.WAV" && p.files[1]?.lastPathComponent == "MONO-000.WAV")
    #expect(abs(p.duration - 2) < 0.01)
    let rec = try R16Recording([root])
    #expect(rec.defaultName == "2025-10-06")   // the date in the folder name; PRJnnn isn't a label
    #expect(R16Recording.dateInName("practice sept 11, 2025")?.date == "2025-09-11")
    #expect(R16Recording.dateInName("2025-02-30") == nil)
    let d = Analyzer.describe(rec, settings: nil)
    #expect(d.tracks.map(\.channel) == [0, 1] && d.sessionName == "2025-10-06")
}

@Test func bandSettingsMergeOverTheDefaults() throws {
    let lib = try tempDir()
    try FileManager.default.createDirectory(at: lib.appending(path: "bands/the-band"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: lib.appending(path: "setups/stereo-mics"), withIntermediateDirectories: true)
    try """
        name: The Band
        publish_dir: ~/Music/x
        channels:
        - {channel: 1, name: bass, roles: [bass]}
        - {channel: 0, name: kick, roles: [drums]}
        detection: {active_db: 10}
        songs: {aliases: {Circle: Red}}
        """.write(to: lib.appending(path: "bands/the-band/band.yaml"), atomically: true, encoding: .utf8)
    try """
        name: stereo-mics
        use_when: {track_count: 2}
        channels:
          - {channel: 0, name: mic L, roles: [room], pan: -1}
          - {channel: 1, name: mic R, roles: [room], pan: 1}
        detection: {roles: [room], extend_db: 18}
        """.write(to: lib.appending(path: "setups/stereo-mics/setup.yaml"), atomically: true, encoding: .utf8)
    let s = try BandSettings.load(band: "The Band", library: lib)
    #expect(s.band == "the-band" && s.name == "The Band" && s.channels.map(\.name) == ["kick", "bass"])
    #expect(s.detection.activeDB == 10 && s.detection.minSongS == 45 && s.detectionRoles == ["drums", "bass"])
    #expect(s.aliases == ["Circle": "Red"] && s.publishDir?.hasSuffix("/Music/x") == true)
    let m = try BandSettings.load(band: "the-band", setup: "stereo-mics", library: lib)
    #expect(m.name == "The Band" && m.channels.map(\.name) == ["mic L", "mic R"] && m.detectionRoles == ["room"])
    #expect(m.detection.extendDB == 18 && m.detection.activeDB == 10)
    // The setup's channels go onto the tracks recorded (R16 tracks 7-8), with their pans.
    let f = m.fitted(to: [7, 6])
    #expect(f.channels.map(\.channel) == [6, 7] && f.channels.map(\.pan) == [-1, 1])
    #expect(m.fitted(to: [0, 1]).channels.map(\.channel) == [0, 1] && m.fitted(to: [1, 2, 3]).channels.map(\.channel) == [0, 1])
    let n = try BandSettings.none(setup: "stereo-mics", library: lib)
    #expect(n.channels.map(\.name) == ["mic L", "mic R"] && n.setup == "stereo-mics")
    #expect(BandSettings.chooseSetup(tracks: [7, 8], requested: nil, library: lib) == "stereo-mics")
    #expect(BandSettings.chooseSetup(tracks: [1, 2, 3], requested: nil, library: lib) == nil)
    #expect(BandSettings.chooseSetup(tracks: [7, 8], requested: "none", library: lib) == nil)
    #expect(Analyzer.bands(library: lib).bands.map(\.name) == ["The Band"])
    #expect(throws: JamError.self) { try DetectParams(["nonsense": 1]) }
}

@Test func sessionNamesHaveTheBand() {
    #expect(Importer.sessionName(date: "2025-10-31", band: "Jacks and Aces", label: "room mics") == "2025-10-31-Jacks and Aces room mics")
    #expect(Importer.sessionName(date: "2025-10-31", band: "Jacks and Aces", label: "") == "2025-10-31-Jacks and Aces")
    #expect(Importer.sessionName(date: "2025-10-31", band: "Snowmound", label: "snowmound practice") == "2025-10-31-snowmound practice")
    #expect(Importer.sessionName(date: "2025-10-31", band: nil, label: " practice ") == "2025-10-31-practice")
    #expect(Importer.sessionName(date: "2025-10-31", label: "") == "2025-10-31")
}
