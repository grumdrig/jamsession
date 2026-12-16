// Phase 0 prototype: play a recording through the mix, with GarageBand-style
// controls per track. Run with `swift run JamSession [recording folder]`.
import AppKit
import AVFoundation
import JamSessionCore
import SwiftUI

@main
struct JamSessionApp: App {
    @State private var model = AppModel()

    init() {
        // Launched from the command line (swift run), not as a bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup("Jam Session") {
            ContentView(model: model)
                .frame(minWidth: 900, minHeight: 500)
                .onAppear {
                    let args = CommandLine.arguments.dropFirst()
                    if let path = args.first { model.open(URL(filePath: path)) }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Recording…") { model.chooseFolder() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.save() }.keyboardShortcut("s").disabled(model.session == nil)
            }
        }
    }
}

@MainActor @Observable
final class AppModel {
    var player: Player?
    var trackNames: [String] = []
    var mixes: [TrackMix] = [] { didSet { applyMix() } }
    var master = MasterMix() { didSet { player?.graph.apply(master) } }
    var status = "Open a recording folder (an R16 project, or one with AUDIO/*.flac)."
    var openSeconds: Double?
    var session: Session?           // when a .jamsession package is open
    var package: URL?

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        player?.pause()
        do {
            let t0 = Date()
            var s: Session?
            let rec: Recording
            if url.pathExtension == SessionPackage.fileExtension {
                s = try SessionPackage.read(url)
                rec = try SessionPackage.recording(s!, in: url)
            } else {
                rec = try Recording(folder: url)
            }
            let p = try Player(recording: rec)
            openSeconds = Date().timeIntervalSince(t0)
            player = p
            session = s
            package = s == nil ? nil : url
            trackNames = rec.tracks.map(\.name)
            if let s {
                master = s.master
                mixes = s.tracks.map(\.mix)
            } else {
                mixes = Array(repeating: { var m = TrackMix(); m.gainDB = -6; return m }(), count: rec.tracks.count)
            }
            p.graph.apply(master)
            status = String(format: "%@: %d tracks, %@, opened in %.2f s", url.lastPathComponent,
                            rec.tracks.count, clock(rec.duration), openSeconds!)
        } catch {
            status = "Couldn't open \(url.path): \(error)"
        }
    }

    /// Saves the mix into the open session package.
    func save() {
        guard var s = session, let package else { return }
        for i in s.tracks.indices where i < mixes.count { s.tracks[i].mix = mixes[i] }
        s.master = master
        do {
            try SessionPackage.write(s, to: package)
            session = s
            status = "Saved \(package.lastPathComponent)"
        } catch {
            status = "Couldn't save: \(error)"
        }
    }

    func applyMix() {
        guard let g = player?.graph else { return }
        for (i, m) in mixes.enumerated() { g.apply(m, track: i) }
    }

    func togglePlay() {
        guard let p = player else { return }
        p.isPlaying ? p.pause() : p.play()
    }

    func renderHere(seconds: Double = 30) {
        guard let p = player else { return }
        let rec = p.recording, mixes = mixes, master = master
        let start = p.position
        let out = FileManager.default.temporaryDirectory.appending(path: "jamsession-render.wav")
        status = "Rendering…"
        Task.detached {
            let result = Result { try OfflineRenderer.render(rec, mixes: mixes, master: master,
                                                             from: start, to: start + seconds, output: out) }
            await MainActor.run {
                switch result {
                case .success(let s):
                    self.status = String(format: "Rendered %.0f s in %.2f s (peak %.2f) to %@",
                                         s.seconds, s.elapsed, s.peak, out.path)
                    NSWorkspace.shared.activateFileViewerSelecting([out])
                case .failure(let e):
                    self.status = "Render failed: \(e)"
                }
            }
        }
    }
}

func clock(_ s: Double) -> String {
    let t = Int(max(0, s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 0) {
            if let p = model.player {
                transport(p)
                Divider()
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(model.mixes.indices, id: \.self) { i in
                            TrackStrip(name: model.trackNames[i], mix: $model.mixes[i])
                        }
                        Divider()
                        masterStrip
                    }
                    .padding()
                }
            } else {
                Spacer()
                Button("Open Recording…") { model.chooseFolder() }
                Spacer()
            }
            Divider()
            Text(model.status).font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    func transport(_ p: Player) -> some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            HStack {
                Button(p.isPlaying ? "Pause" : "Play") { model.togglePlay() }
                    .keyboardShortcut(.space, modifiers: [])
                    .frame(width: 70)
                Text(clock(scrub ?? p.position)).monospacedDigit().frame(width: 70)
                Slider(value: Binding(get: { scrub ?? p.position }, set: { scrub = $0 }),
                       in: 0...max(1, p.recording.duration)) { editing in
                    if !editing, let s = scrub { p.seek(to: s); scrub = nil }
                }
                Text(clock(p.recording.duration)).monospacedDigit()
                Button("Render 30 s") { model.renderHere() }
            }
            .padding()
        }
    }

    var masterStrip: some View {
        VStack(alignment: .leading) {
            Text("Master").font(.headline)
            Picker("Ambience", selection: $model.master.ambienceRoom) {
                ForEach(reverbPresets, id: \.1) { Text($0.0).tag($0.1) }
            }
            .frame(width: 200)
            Picker("Reverb", selection: $model.master.reverbRoom) {
                ForEach(reverbPresets, id: \.1) { Text($0.0).tag($0.1) }
            }
            .frame(width: 200)
            LabeledSlider(label: "Level", value: $model.master.gainDB, range: -24...0, unit: "dB")
        }
        .frame(width: 210)
    }
}

let reverbPresets: [(String, Int)] = [
    ("Small room", AVAudioUnitReverbPreset.smallRoom), ("Medium room", .mediumRoom),
    ("Large room", .largeRoom), ("Medium hall", .mediumHall), ("Large hall", .largeHall),
    ("Plate", .plate), ("Medium chamber", .mediumChamber), ("Large chamber", .largeChamber),
    ("Cathedral", .cathedral),
].map { ($0.0, $0.1.rawValue) }

struct TrackStrip: View {
    let name: String
    @Binding var mix: TrackMix

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.headline).lineLimit(1)
                Spacer()
                Toggle("Mute", isOn: $mix.mute).toggleStyle(.button).controlSize(.small)
            }
            LabeledSlider(label: "Level", value: $mix.gainDB, range: -36...12, unit: "dB")
            LabeledSlider(label: "Pan", value: $mix.pan, range: -1...1, unit: "")
            LabeledSlider(label: "Low", value: $mix.lowDB, range: -12...12, unit: "dB")
            LabeledSlider(label: "Mid", value: $mix.midDB, range: -12...12, unit: "dB")
            LabeledSlider(label: "High", value: $mix.highDB, range: -12...12, unit: "dB")
            LabeledSlider(label: "Compress", value: $mix.compression, range: 0...1, unit: "")
            LabeledSlider(label: "Ambience", value: $mix.ambience, range: 0...1, unit: "")
            LabeledSlider(label: "Reverb", value: $mix.reverb, range: 0...1, unit: "")
        }
        .frame(width: 170)
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct LabeledSlider: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(unit.isEmpty ? String(format: "%.2f", value) : String(format: "%+.1f %@", value, unit))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
                .onTapGesture(count: 2) { value = range.contains(0) ? 0 : range.lowerBound }
        }
    }
}
