import AppKit
import JamSessionCore
import SwiftUI

/// The import dialog, shown after choosing R16 folder(s) in the Open dialog.
/// While you set the date and band (listening to the recording to tell which
/// band it is), the recording is copied as FLAC and the band is recognised, in
/// the background. Import asks where to save the session.
struct ImportView: View {
    @ObservedObject var model: ImportModel
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.title).font(.headline)
            PreviewPlayer(model: model)
            Form {
                DatePicker("Session Date", selection: $model.date, displayedComponents: .date)
                LabeledContent("Band") {
                    HStack(spacing: 10) {
                        Picker(selection: Binding(get: { model.bandChoice },
                                                  set: { model.bandChoice = $0; model.bandChosenByUser = true })) {
                            Text("Choose…").tag(String?.none)
                            Text("No band").tag(Optional(ImportModel.noBand))
                            Divider()
                            ForEach(model.bands) { Text($0.name).tag(Optional($0.id)) }
                        } label: { EmptyView() }
                        .pickerStyle(.menu)
                        .fixedSize()
                        Text(model.recognition).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Toggle("Move source recordings to trash after import", isOn: $model.trashOriginal)
            }
            .formStyle(.columns)

            if let p = model.progress {
                ProgressView(value: p).controlSize(.small)
            }
            HStack {
                Text(model.status).font(.caption).foregroundStyle(model.failed ? .red : .secondary)
                    .lineLimit(2)
                    .help(model.copyingFromCard ? "Copying the recording off the card in one go, so finding the songs and "
                          + "encoding the audio don't each read it from the card. Cancel stops it." : "")
                Spacer()
                if model.importing { ProgressView().controlSize(.small) }
                Button("Cancel") { model.cancel(); dismissWindow(id: "import") }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { model.startImport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canImport)
            }
        }
        .padding(20)
        .frame(width: 620)
        .onChange(of: model.finished) { if model.finished { dismissWindow(id: "import") } }
        .task {   // shown without a recording chosen (e.g. reopened by the system): close it
            try? await Task.sleep(for: .milliseconds(300))
            if model.folders.isEmpty { dismissWindow(id: "import") }
        }
        .onAppear { model.isOpen = true }
        .onDisappear {
            model.isOpen = false
            let imported = model.finished
            model.cancel()
            if !imported && NSDocumentController.shared.documents.isEmpty && !AppState.shared.terminating {
                openWindow(id: "welcome")
            }
        }
    }
}

/// Plays the recording, with its waveform (and the songs found, once they are)
/// to click or drag in.
struct PreviewPlayer: View {
    @ObservedObject var model: ImportModel
    @State private var scrub: Double?
    static let width: CGFloat = 520

    var body: some View {
        HStack(spacing: 10) {
            Button { model.togglePlay() } label: {
                Image(systemName: model.player?.isPlaying == true ? "pause.fill" : "play.fill").frame(width: 20, height: 20)
            }
            .disabled(model.player == nil)
            TimelineView(.periodic(from: .now, by: 1 / 30)) { _ in
                let duration = max(1, model.duration)
                let t = scrub ?? model.player?.position ?? 0
                VStack(spacing: 2) {
                    Canvas { ctx, size in
                        let w = model.overview
                        if !w.isEmpty {
                            var path = Path()
                            let mid = size.height / 2
                            for x in 0..<Int(size.width) {
                                let i = min(w.count - 1, x * w.count / max(1, Int(size.width)))
                                let h = max(0.5, CGFloat(w[i]) * (mid - 1))
                                path.addRect(CGRect(x: CGFloat(x), y: mid - h, width: 1, height: 2 * h))
                            }
                            ctx.fill(path, with: .color(.teal))
                        }
                        let x = CGFloat(t / duration) * size.width
                        ctx.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.red))
                    }
                    .frame(height: 56)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
                    Canvas { ctx, size in
                        for s in model.songs {
                            let r = CGRect(x: CGFloat(s.start / duration) * size.width, y: 0,
                                           width: max(1, CGFloat((s.end - s.start) / duration) * size.width), height: size.height)
                            ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(.accentColor.opacity(0.5)))
                        }
                    }
                    .frame(height: 6)
                    HStack {
                        Text(clock(t)).monospacedDigit()
                        Spacer()
                        if let n = model.songCount { Text("Identified \(n) songs") }
                        Spacer()
                        Text(clock(model.duration)).monospacedDigit()
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    scrub = max(0, min(1, g.location.x / Self.width)) * duration
                }.onEnded { _ in
                    if let s = scrub { model.player?.seek(to: s) }
                    scrub = nil
                })
            }
            .frame(width: Self.width)
        }
    }
}

@MainActor
final class ImportModel: ObservableObject {
    static let shared = ImportModel()
    static let noBand = "none"

    @Published var folders: [URL] = []
    @Published var info: RecordingDescription?
    @Published var date = Date()
    /// The recording's description (from its folder's name), for the album's title and folder.
    var label = ""
    @Published var bandChoice: String?          // a band id, "none", or nil (not chosen yet)
    var bandChosenByUser = false
    @Published private(set) var recognizedBand: String?
    @Published private(set) var songCount: Int?
    @Published var bands: [Band] = []
    /// Where the Save panel starts, and the partial copy is made: the folder last saved in.
    var destination: URL
    @Published var trashOriginal = false
    @Published var recognition = "" { didSet { testLog(recognition) } }
    @Published var status = "" { didSet { testLog(status) } }
    /// With -testImportGo, each step goes to stderr with the time since launch.
    private func testLog(_ s: String) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "testImportGo") || d.double(forKey: "testImportCancel") > 0 else { return }
        FileHandle.standardError.write(Data(String(format: "%7.1f  %@\n", ProcessInfo.processInfo.systemUptime - Self.started, s).utf8))
    }
    private static let started = ProcessInfo.processInfo.systemUptime
    @Published var failed = false
    /// How far the current step (copying off a card, encoding) has got, for a bar.
    @Published var progress: Double?
    @Published private(set) var copyingFromCard = false
    @Published var importing = false
    @Published var finished = false
    var isOpen = false
    @Published private(set) var player: Player?
    @Published private(set) var overview: [Float] = []
    @Published private(set) var songs: [Analysis.Song] = []

    private var staging: URL?
    /// Where the recording's read from: the chosen folders, or for a card a
    /// copy of them on this Mac (`localCopy`, removed afterwards).
    private var sourceFolders: [URL] = []
    private var localCopy: URL?
    private var cardTask: Task<[URL], Error>?
    private var copyTask: Task<[String: String], Error>?
    private var autoTask: Task<Analysis, Error>?
    private var peaks: [Peaks?] = []
    private var generation = 0     // so results from an earlier, cancelled import are ignored

    init() {
        let saved = UserDefaults.standard.string(forKey: "importDestination")
        destination = saved.map { URL(filePath: $0) } ?? Library.standardURL.appending(path: "Sessions")
        removeLeftovers()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                if let staging = ImportModel.shared.staging { try? FileManager.default.removeItem(at: staging) }
                if let local = ImportModel.shared.localCopy { try? FileManager.default.removeItem(at: local) }
            }
        }
    }

    /// Partial copies left by an import that didn't finish (the app quit or crashed).
    private func removeLeftovers() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix(".importing-") {
            try? fm.removeItem(at: url)
        }
    }

    var title: String {
        folders.isEmpty ? "Import Recording" : "Import " + folders.map(\.lastPathComponent).joined(separator: " + ")
    }
    var duration: Double { info?.duration ?? 0 }
    var dateString: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    var sessionName: String {
        Importer.sessionName(date: dateString, band: bandChoice) { name in
            FileManager.default.fileExists(atPath: self.destination.appending(path: "\(name).\(SessionPackage.fileExtension)").path)
        }
    }
    var albumTitle: String { Importer.albumTitle(date: dateString, description: label) }
    var canImport: Bool {
        info != nil && copyTask != nil && bandChoice != nil && !importing && !finished
    }

    /// Asks for the R16 folder(s), then shows the dialog.
    func chooseAndBegin(open: () -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Choose an R16 project folder (or several, recorded one after another)"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        begin(panel.urls.sorted { $0.lastPathComponent < $1.lastPathComponent })
        open()
    }

    func begin(_ urls: [URL]) {
        cancel()
        generation += 1
        let gen = generation
        folders = urls
        info = nil; songs = []; overview = []; peaks = []
        label = ""; bandChoice = nil; bandChosenByUser = false; recognizedBand = nil; songCount = nil
        finished = false; failed = false
        recognition = "Recognizing…"
        status = "Reading the recording…"
        Task {
            if bands.isEmpty {
                bands = (try? await Analyzer.background { Analyzer.bands().bands }) ?? []
            }
        }
        Task {
            do {
                var d = try await Importer.describe(urls)   // headers: quick, even from a card
                guard gen == generation else { return }
                info = d
                label = d.label
                if let day = Self.parseDate(d.date) { date = day }
                var sources = urls
                // For testing: -testImportCancel <s> cancels that long after starting.
                let cancelAfter = UserDefaults.standard.double(forKey: "testImportCancel")
                if cancelAfter > 0 {
                    Task {
                        try? await Task.sleep(for: .seconds(cancelAfter))
                        self.cancel()
                        self.status = "Cancelled"
                    }
                }
                if urls.contains(where: Importer.isOnExternalDrive) {
                    // Off a card, everything at once is slow: copy it here first, in one pass.
                    sources = try await copyOffCard(urls, gen)
                    guard gen == generation else { return }
                    d = try await Importer.describe(sources)
                    info = d
                }
                sourceFolders = sources
                let rec = try Importer.preview(d)
                let p = try Player(recording: rec)
                for i in 0..<rec.tracks.count { var m = TrackMix(); m.gainDB = -9; p.graph.apply(m, track: i) }
                player = p
                loadPeaks(rec, gen)
                startCopy(d, gen)
                startRecognition(gen)
            } catch {
                guard gen == generation else { return }
                fail("Can't read the recording: \(error.localizedDescription)")
            }
        }
    }

    /// Copies the recording off a card (or the R16 over USB) to next to
    /// where the session will go, showing how far it's got.
    private func copyOffCard(_ urls: [URL], _ gen: Int) async throws -> [URL] {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let local = try Importer.stagingFolder(in: destination)
        localCopy = local
        let volume = (try? urls[0].resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "the card"
        let start = Date()
        copyingFromCard = true
        status = "Copying the recording off \(volume)…"
        progress = 0
        let task = Task.detached(priority: .userInitiated) {
            try Importer.copyFolders(urls, to: local) { done, total in
                Task { @MainActor in
                    guard gen == self.generation else { return }
                    self.showCardProgress(done, total, since: start, from: volume)
                }
            }
        }
        cardTask = task
        defer { copyingFromCard = false; cardTask = nil; progress = nil }
        return try await task.value
    }

    private func showCardProgress(_ done: Int64, _ total: Int64, since start: Date, from volume: String) {
        progress = Double(done) / Double(max(1, total))
        let gb = { (n: Int64) in String(format: "%.1f", Double(n) / 1e9) }
        var s = "Copying the recording off \(volume): \(gb(done)) of \(gb(total)) GB"
        let elapsed = Date().timeIntervalSince(start)
        if elapsed > 2, done > 0 {
            let rate = Double(done) / elapsed
            let left = Int(Double(total - done) / rate)
            s += String(format: " (%.0f MB/s, ", rate / 1e6)
                + (left >= 60 ? "about \(left / 60) min \(left % 60) s left)" : "about \(left) s left)")
        }
        status = s
    }

    private func loadPeaks(_ rec: Recording, _ gen: Int) {
        let clips = rec.tracks.flatMap { t in t.clips.map { ($0.url, Double($0.position) / rec.sampleRate) } }
        let positions = clips.map(\.1)
        peaks = Array(repeating: nil, count: clips.count)
        for (i, (url, _)) in clips.enumerated() {
            Task.detached(priority: .userInitiated) {
                let p = try? Peaks.load(url)
                await MainActor.run {
                    guard gen == self.generation, i < self.peaks.count else { return }
                    self.peaks[i] = p
                    self.updateOverview(positions)
                }
            }
        }
    }

    private func updateOverview(_ positions: [Double]) {
        let n = Int(PreviewPlayer.width), d = max(1, duration)
        overview = (0..<n).map { x in
            let a = Double(x) / Double(n) * d, b = Double(x + 1) / Double(n) * d
            // The average of the tracks' peaks: quieter between songs than the loudest track.
            var sum: Float = 0, n: Float = 0
            for (k, p) in peaks.enumerated() {
                guard let p else { continue }
                sum += p.maxAmplitude(from: a - positions[k], to: b - positions[k]); n += 1
            }
            return n > 0 ? min(1, 1.5 * sum / n) : 0
        }
    }

    private func startCopy(_ d: RecordingDescription, _ gen: Int) {
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let staging = try Importer.stagingFolder(in: destination)
            self.staging = staging
            let task = Task.detached {
                try await Importer.copy(d, to: staging, progress: { f in
                    Task { @MainActor in
                        guard gen == self.generation else { return }
                        let percent = "(\(Int(f * 100))%)…"
                        self.progress = f < 1 ? f : nil
                        if !self.importing { self.status = "Encoding audio as FLAC \(percent)" }
                        else if self.status.hasPrefix("Finishing audio encoding") { self.status = "Finishing audio encoding \(percent)" }
                    }
                })
            }
            copyTask = task
            Task {
                let ok = (try? await task.value) != nil
                guard gen == generation, !importing else { return }
                if ok { status = "" } else { fail("Encoding the audio as FLAC failed.") }
            }
        } catch {
            fail("Can't copy to \(destination.path): \(error.localizedDescription)")
        }
    }

    private func startRecognition(_ gen: Int) {
        let urls = sourceFolders
        let task = Task.detached {
            try await Importer.analyze(urls, band: nil, progress: { f in
                Task { @MainActor in
                    guard gen == self.generation, self.recognizedBand == nil else { return }
                    self.recognition = "Recognizing (\(Int(f * 100))%)…"
                }
            })
        }
        autoTask = task
        Task {
            do {
                let a = try await task.value
                guard gen == generation else { return }
                songs = a.songs
                songCount = a.songs.count
                if let band = a.band, let name = a.bandName {
                    recognizedBand = band
                    recognition = "Recognized as \(name)"
                    if !bandChosenByUser { bandChoice = band }
                    // -testImportGo YES: import as soon as the band's recognized.
                    if UserDefaults.standard.bool(forKey: "testImportGo") { startImport() }
                } else {
                    recognition = "Not recognized"
                }
            } catch {
                guard gen == generation else { return }
                recognition = "Couldn't recognize the band: \(error.localizedDescription)"
            }
        }
    }

    func togglePlay() {
        guard let player else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        objectWillChange.send()
    }

    /// Asks where to save the session (the band-date name to start with); nil if cancelled.
    /// With -testImportGo, the destination folder and that name without asking.
    private func chooseSaveLocation() -> URL? {
        let ext = SessionPackage.fileExtension
        if UserDefaults.standard.bool(forKey: "testImportGo") {
            return destination.appending(path: "\(sessionName).\(ext)")
        }
        let panel = NSSavePanel()
        panel.title = "Save the Imported Session"
        panel.prompt = "Import"
        panel.allowedContentTypes = [.jamSession]
        panel.canCreateDirectories = true
        panel.directoryURL = destination
        panel.nameFieldStringValue = "\(sessionName).\(ext)"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let parent = url.deletingLastPathComponent()
        if parent.standardizedFileURL != destination.standardizedFileURL {
            destination = parent
            UserDefaults.standard.set(parent.path, forKey: "importDestination")
        }
        return url
    }

    func startImport() {
        guard copyTask != nil, bandChoice != nil else { return }
        player?.pause()
        guard let url = chooseSaveLocation() else { return }   // cancelled: back to the dialog
        if NSDocumentController.shared.documents.contains(where: { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
            fail("\(url.lastPathComponent) is open; close it to replace it, or import under another name.")
            return
        }
        guard let copyTask, let choice = bandChoice else { return }
        importing = true
        failed = false
        let gen = generation, urls = folders, readFrom = sourceFolders, auto = autoTask, recognized = recognizedBand
        let fromCard = localCopy != nil
        let name = url.deletingPathExtension().lastPathComponent, dest = url.deletingLastPathComponent()
        let album = albumTitle, date = dateString, trash = trashOriginal
        Task {
            do {
                status = "Finishing audio encoding…"
                let copies = try await copyTask.value
                // Waveforms from the source WAVs while the songs are found, so
                // the new session opens with them drawn.
                let sources = Array(copies.keys)
                let peaksTask = Task.detached(priority: .utility) { () -> [String: Peaks] in
                    await withTaskGroup(of: (String, Peaks?).self) { g in
                        for src in sources { g.addTask { (src, try? Peaks.compute(URL(filePath: src))) } }
                        var out: [String: Peaks] = [:]
                        for await (src, p) in g { if let p { out[src] = p } }
                        return out
                    }
                }
                status = "Finding the songs…"
                let a: Analysis
                if choice == recognized, let done = try? await auto?.value {
                    a = done   // already analyzed with this band
                } else {
                    a = try await Importer.analyze(readFrom, band: choice)
                }
                guard gen == generation, let staging else { return }
                var session = Importer.makeSession(a, copies: copies, name: name, date: date)
                if fromCard { session.sources = urls.map(\.path) }   // the card, not the copy read here
                session.title = album      // filled in, so it can be seen and changed
                // The band's default mix, if one's been saved from Jam Session
                // (not one read from a REAPER template: its plugins' gains are missing).
                if let found = try? BandMix.load(band: session.band, setup: session.setup), found.1.isSaved {
                    session.apply(found.0)
                }
                // Replacing a session (the Save panel asked): the old one goes to the Trash.
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
                let package = try Importer.finish(staging: staging, session: session, into: dest)
                self.staging = nil
                status = "Drawing the waveforms…"
                for (src, p) in await peaksTask.value {
                    if let rel = copies[src] { try? Peaks.store(p, for: package.appending(path: rel)) }
                }
                if trash {
                    for u in urls { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
                }
                player?.pause()
                player = nil
                if let local = localCopy { try? FileManager.default.removeItem(at: local); localCopy = nil }
                finished = true
                importing = false
                _ = try await NSDocumentController.shared.openDocument(withContentsOf: package, display: true)
            } catch {
                importing = false
                fail("Import failed: \(error.localizedDescription)")
            }
        }
    }

    /// Stops everything and removes the partial copy.
    func cancel() {
        player?.pause()
        guard !finished else { return }
        generation += 1
        copyTask?.cancel()
        autoTask?.cancel()
        progress = nil
        if let local = localCopy {
            let card = cardTask
            card?.cancel()
            Task.detached { _ = try? await card?.value; try? FileManager.default.removeItem(at: local) }
        }
        localCopy = nil
        cardTask = nil
        if let staging, let task = copyTask {
            Task { _ = try? await task.value; try? FileManager.default.removeItem(at: staging) }
        } else if let staging {
            try? FileManager.default.removeItem(at: staging)
        }
        staging = nil
        copyTask = nil
        autoTask = nil
        player = nil
        importing = false
    }

    private func fail(_ message: String) {
        status = message
        failed = true
    }

    static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        return f.date(from: s)
    }
}
