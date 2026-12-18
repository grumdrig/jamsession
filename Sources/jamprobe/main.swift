// Headless measurements for the Phase 0 prototype.
import AVFoundation
import JamSessionCore

func usage() -> Never {
    print("""
    usage: jamprobe open <recording dir>
           jamprobe seek <recording dir> [count]
           jamprobe flac <in> <out.flac>
           jamprobe render <recording dir> <start s> <end s> <out.wav> [--effects]
           jamprobe import <R16 dir>... --into <folder> [--band B] [--name N]
           jamprobe session <package.jamsession>
           jamprobe peaks <recording dir>
           jamprobe publish <package.jamsession> --into <album folder> [--go]   (dry run unless --go; trashes nothing: deletes)
           jamprobe learn <package.jamsession> --library <folder>   (a copy of the library, for testing)
           jamprobe identify <package.jamsession> <song number> [<how many matches>]
           jamprobe lufs <audio file>...
           jamprobe compare <R16 folder>... [--band <id>|none]   (the Swift analysis vs the Python helper's)
           jamprobe bandmix <band>   (the band's default mix: mix.json, else from template.RPP)
           jamprobe quiet <package.jamsession>      (each track's peak level per song)
           jamprobe levels <package.jamsession>     (what Suggest Levels would set; uncached)
    """)
    exit(2)
}

func time<T>(_ f: () throws -> T) rethrows -> (T, Double) {
    let t0 = Date(); let r = try f(); return (r, Date().timeIntervalSince(t0))
}

func timeAsync<T>(_ f: () async throws -> T) async rethrows -> (T, Double) {
    let t0 = Date(); let r = try await f(); return (r, Date().timeIntervalSince(t0))
}

func mb(_ url: URL) -> Double {
    Double((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_048_576
}

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { usage() }

do {
    switch cmd {
    case "open":
        guard args.count == 2 else { usage() }
        let (rec, t) = try time { try Recording(folder: URL(filePath: args[1])) }
        print(String(format: "%d tracks, %.1f min at %.0f Hz, opened in %.3f s",
                     rec.tracks.count, rec.duration / 60, rec.sampleRate, t))
        for tr in rec.tracks { print("  \(tr.name)  \(tr.frames) frames") }

    case "seek":
        // Random-access reads: what scrubbing and starting playback anywhere cost.
        guard args.count >= 2 else { usage() }
        let rec = try Recording(folder: URL(filePath: args[1]))
        let count = args.count > 2 ? Int(args[2]) ?? 50 : 50
        for tr in rec.tracks { let url = tr.clips[0].url
            let f = try AVAudioFile(forReading: url)
            let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096)!
            var times: [Double] = []
            if args.contains("--warm") {   // read the last frames first, so the decoder indexes the file
                let (_, t) = try time {
                    f.framePosition = f.length - 4096; try f.read(into: buf, frameCount: 4096)
                }
                print(String(format: "  warm-up %.0f ms", t * 1000))
            }
            for _ in 0..<count {
                f.framePosition = .random(in: 0..<(f.length - 4096))
                let (_, t) = try time { try f.read(into: buf, frameCount: 4096) }
                times.append(t)
            }
            let first = times.removeFirst()
            times.sort()
            print(String(format: "  %@  first %.1f ms, then median %.2f ms, worst %.2f ms",
                         url.lastPathComponent, first * 1000, times[times.count / 2] * 1000,
                         times.last! * 1000))
        }

    case "flac":
        guard args.count == 3 else { usage() }
        let src = URL(filePath: args[1]), dst = URL(filePath: args[2])
        let (_, t) = try time { try FLAC.encode(src, to: dst) }
        let (same, tv) = try time { try FLAC.samplesEqual(src, dst) }
        print(String(format: "%.0f MB -> %.0f MB (%.0f%%) in %.1f s; verify %.1f s: %@",
                     mb(src), mb(dst), 100 * mb(dst) / mb(src), t, tv, same ? "identical" : "DIFFERENT"))
        if !same { exit(1) }

    case "render":
        guard args.count >= 5, let a = Double(args[2]), let b = Double(args[3]) else { usage() }
        let rec = try Recording(folder: URL(filePath: args[1]))
        var mix = TrackMix()
        if args.contains("--effects") {   // every effect on, to measure the cost
            mix.lowDB = 2; mix.midDB = -2; mix.highDB = 3; mix.compression = 0.5; mix.ambience = 0.3
        }
        let mixes = rec.tracks.indices.map { i -> TrackMix in
            var m = mix; m.pan = rec.tracks.count > 1 ? -0.8 + 1.6 * Float(i) / Float(rec.tracks.count - 1) : 0
            m.gainDB = -6; return m
        }
        let s = try OfflineRenderer.render(rec, mixes: mixes, master: MasterMix(), from: a, to: b,
                                           output: URL(filePath: args[4]))
        print(String(format: "%.0f s of audio in %.2f s: %.0fx realtime (%.1f%% of one core to play live); peak %.2f",
                     s.seconds, s.elapsed, s.speed, 100 / s.speed, s.peak))

    case "import":
        var dirs: [URL] = [], into: URL?, opts = Importer.Options()
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--into": into = it.next().map { URL(filePath: $0) }
            case "--band": opts.band = it.next()
            case "--name": opts.name = it.next()
            default: dirs.append(URL(filePath: a))
            }
        }
        guard let into, !dirs.isEmpty else { usage() }
        let (_, t) = try await timeAsync {
            try await Importer.importRecording(dirs, into: into, options: opts)
        }
        print(String(format: "import took %.1f s", t))

    case "publish":
        guard args.count >= 4, args[2] == "--into" else { usage() }
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        let folder = URL(filePath: args[3])
        let plan = try Publisher.plan(s, artist: "Test", target: .album(folder))
        for i in plan.items {
            print("  \(i.filename)  id \(i.siteID)\(i.siteID != i.songID ? " (taken over)" : "")"
                  + (i.replaces.map { "  replaces \($0)" } ?? ""))
        }
        print("trash: \(plan.trash.map(\.lastPathComponent).sorted().joined(separator: ", "))")
        print("others: \(plan.others.keys.sorted().joined(separator: ", "))")
        for w in plan.warnings { print("warning: \(w)") }
        if args.contains("--go") {
            let (_, t) = try time {
                try Publisher.run(plan, session: s, package: pkg, trash: { try FileManager.default.removeItem(at: $0) }) {
                    print("  \($0.message)")
                }
            }
            print(String(format: "published in %.1f s", t))
        }

    case "learn":
        guard args.count == 4, args[2] == "--library" else { usage() }
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        guard let req = try s.learnRequest(package: pkg) else { print("nothing to learn"); break }
        let r: LearnResult
        if ProcessInfo.processInfo.environment["JAMPROBE_PYTHON"] != nil {
            let helper = Helper(pythonDir: Helper.standard.pythonDir, library: URL(filePath: args[3]))
            r = try await helper.run("learn", req, as: LearnResult.self)
        } else {
            r = try Analyzer.learn(req, library: URL(filePath: args[3]))
        }
        print("learned \(r.learned.count): \(r.learned.joined(separator: ", "))")
        if !r.skipped.isEmpty { print("skipped: \(r.skipped.joined(separator: ", "))") }

    case "identify":
        guard args.count >= 3, let n = Int(args[2]) else { usage() }
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        guard var req = try s.identifyRequest(song: n - 1, package: pkg) else { print("no band"); break }
        if args.count > 3, let count = Int(args[3]) { req.count = count }
        let (r, t) = try await timeAsync { try await Helper.standard.run("identify", req, as: IdentifyResult.self) }
        let (w, tw) = try time { try Analyzer.identify(req) }
        print("\(s.songs[n - 1].name): python guess \(r.guess ?? "-") (\(r.level)) \(String(format: "%.1f s", t)); "
              + "swift \(w.guess ?? "-") (\(w.level)) \(String(format: "%.2f s", tw))")
        for (a, b) in zip(r.matches, w.matches) {
            print(String(format: "  %.4f  %-24@ %.4f  %@%@", a.cost, a.name as NSString, b.cost, b.name, a.name == b.name ? "" : "  ≠"))
        }

    case "bandmix":
        guard args.count == 2 else { usage() }
        guard let (m, src) = try BandMix.load(band: args[1], setup: nil) else { print("no mix for \(args[1])"); break }
        print("from \(src.url.path)")
        for t in m.tracks {
            print(String(format: "  %-18@ %6.1f dB  pan %+.2f  amb %.2f  rev %.2f%@", t.name as NSString, t.mix.gainDB,
                         t.mix.pan, t.mix.ambience, t.mix.reverb, t.mix.mute ? "  muted" : ""))
        }

    case "analyze":   // analyze <R16 folder>... [--band <band>]: what import finds (Swift only)
        var dirs: [URL] = [], band: String?
        var i = 1
        while i < args.count {
            if args[i] == "--band", i + 1 < args.count { band = args[i + 1]; i += 2 } else { dirs.append(URL(filePath: args[i])); i += 1 }
        }
        let (a, t) = try time { try Analyzer.analyze(dirs, band: band) }
        print(String(format: "%.1f s; band %@, setup %@; tried %@", t, a.band ?? "-", a.setup ?? "-",
                     a.bandsTried.map { "\($0.band) \($0.confident)" }.joined(separator: ", ")))
        for t in a.tracks { print("  track \(t.channel + 1): \(t.name ?? "-")" + (t.pan.map { ", pan \($0)" } ?? "")) }
        for s in a.songs { print(String(format: "  %7.1f-%7.1f %@ (%@)", s.start, s.end, s.name, s.guess)) }

    case "compare":
        var dirs: [URL] = [], band: String?
        var i = 1
        while i < args.count {
            if args[i] == "--band", i + 1 < args.count { band = args[i + 1]; i += 2 } else { dirs.append(URL(filePath: args[i])); i += 1 }
        }
        let (py, tp) = try await timeAsync {
            try await Helper.standard.run("analyze", AnalyzeRequest(recordings: dirs.map(\.path), band: band), as: Analysis.self)
        }
        let (sw, ts) = try time { try Analyzer.analyze(dirs, band: band) }
        print(String(format: "python %.1f s, swift %.1f s", tp, ts))
        print("band: python \(py.band ?? "-") swift \(sw.band ?? "-"); setup \(py.setup ?? "-") / \(sw.setup ?? "-")")
        print("tried: python \(py.bandsTried.map { "\($0.band) \($0.confident)" }) swift \(sw.bandsTried.map { "\($0.band) \($0.confident)" })")
        print("name: \(py.sessionName) / \(sw.sessionName); recorded \(py.recorded ?? "-") / \(sw.recorded ?? "-"); r16 \(py.r16Project ?? "-") / \(sw.r16Project ?? "-")")
        print("duration \(py.duration) / \(sw.duration); tracks \(py.tracks.count) / \(sw.tracks.count)")
        for (a, b) in zip(py.tracks, sw.tracks) where a.channel != b.channel || a.name != b.name || abs(a.duration - b.duration) > 0.01 || a.file != b.file {
            print("  track differs: \(a.channel) \(a.name ?? "-") \(a.duration) \(a.file) / \(b.channel) \(b.name ?? "-") \(b.duration) \(b.file)")
        }
        print("songs \(py.songs.count) / \(sw.songs.count)")
        for k in 0..<max(py.songs.count, sw.songs.count) {
            let a = k < py.songs.count ? py.songs[k] : nil, b = k < sw.songs.count ? sw.songs[k] : nil
            let same = a != nil && b != nil && abs(a!.start - b!.start) < 0.01 && abs(a!.end - b!.end) < 0.01 && a!.name == b!.name && a!.guess == b!.guess
            func show(_ s: Analysis.Song?) -> String { s.map { String(format: "%7.1f-%7.1f %@ (%@)", $0.start, $0.end, $0.name, $0.guess) } ?? "-" }
            print((same ? "  " : "≠ ") + show(a) + (same ? "" : "   |   " + show(b)))
        }

    case "envelope":   // envelope <audio file> <out.f32>: the loudness envelope (float32 dB per 0.5 s)
        let l = try Loudness.compute(URL(filePath: args[1]))
        try l.db.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(filePath: args[2]))
        print("\(l.db.count) windows")

    case "bench-identify":   // bench-identify <session> <song number>
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        guard let req = try s.identifyRequest(song: Int(args[2])! - 1, package: pkg) else { break }
        let (readers, t1) = try time { try Analyzer.readers(req.tracks) }
        let (print, t2) = try time { try TimelineReader.soundprint(readers, start: req.start, end: req.end) }
        let settings = try BandSettings.load(band: req.band)
        let lib = settings.songLibrary
        let (n, t3) = time { lib.songs().count }
        let (_, t4) = time { lib.ranked(print, excludeGroup: req.excludeGroup) }
        Swift.print(String(format: "open %.2f, read+chroma %.2f, load library (%d songs) %.2f, rank %.2f", t1, t2, n, t3, t4))

    case "lufs":
        for path in args.dropFirst() {
            let (l, t) = try time { try LUFS.integrated(URL(filePath: path)) }
            print(String(format: "%.2f LUFS  (%.2f s)  %@", l, t, path))
        }

    case "quiet":
        guard args.count == 2 else { usage() }
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        let peaks = try s.tracks.map { try $0.clips.map { try Peaks.load(pkg.appending(path: $0.file)) } }
        print(s.tracks.map { String($0.name.prefix(8)).padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
        for (i, song) in s.songs.enumerated() {
            let row = s.tracks.indices.map { ti -> String in
                let a = s.peakLevel(song: i, track: ti, peaks: peaks[ti])
                return String(format: "%-9.0f", 20 * log10(max(a, 1e-6)))
            }
            print(row.joined(), song.name)
        }

    case "peaks":
        guard args.count == 2 else { usage() }
        let rec = try Recording(folder: URL(filePath: args[1]))
        let urls = rec.tracks.flatMap { $0.clips.map(\.url) }
        let (_, t) = try time {
            DispatchQueue.concurrentPerform(iterations: urls.count) { i in _ = try? Peaks.compute(urls[i]) }
        }
        print(String(format: "peaks for %d files in %.2f s (in parallel)", urls.count, t))

    case "levels":
        guard args.count == 2 else { usage() }
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        let urls = s.tracks.map { $0.clips.map { pkg.appending(path: $0.file) } }
        struct Box: @unchecked Sendable { var v: [[Loudness]] }
        let box = Box(v: urls.map { $0.map { _ in Loudness(db: []) } })
        let lock = NSLock()
        nonisolated(unsafe) var out = box
        let flat = urls.enumerated().flatMap { i, c in c.indices.map { (i, $0) } }
        let (_, t) = try time {
            DispatchQueue.concurrentPerform(iterations: flat.count) { k in
                let (i, j) = flat[k]
                let l = (try? Loudness.compute(urls[i][j])) ?? Loudness(db: [])
                lock.lock(); out.v[i][j] = l; lock.unlock()
            }
        }
        print(String(format: "measured %d files in %.2f s (in parallel)", flat.count, t))
        let levels = s.suggestedLevels(envelopes: out.v)
        for g in s.songs {
            let changes = s.tracks.compactMap { tr -> String? in
                let v = levels[g.id]?[tr.id] ?? 0
                return v == 0 ? nil : String(format: "%@ %+.1f", tr.name, v)
            }
            if !changes.isEmpty { print("  \(g.name): \(changes.joined(separator: ", ")) dB") }
        }

    case "session":
        guard args.count == 2 else { usage() }
        let pkg = URL(filePath: args[1])
        let s = try SessionPackage.read(pkg)
        print("\(s.name)  band \(s.band ?? "-")  \(s.tracks.count) tracks  \(s.songs.count) songs")
        for t in s.tracks { print("  track \(t.name): \(t.clips.map(\.file).joined(separator: ", "))") }
        for g in s.songs {
            print(String(format: "  %8.1f %8.1f  %@%@  [%@]", g.start, g.end, g.name, g.nameGuessed ? " ?" : "", g.id))
        }
        let rec = try SessionPackage.recording(s, in: pkg)
        print(String(format: "recording: %d tracks, %.1f min", rec.tracks.count, rec.duration / 60))

    default:
        usage()
    }
} catch {
    print("error: \(error)")
    exit(1)
}
