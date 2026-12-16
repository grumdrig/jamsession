import JamSessionCore
import SwiftUI

/// Makes a session from an R16 project folder (or several, recorded one after
/// another). A first version of the import wizard (phase 5).
struct ImportView: View {
    @StateObject private var model = ImportModel()

    var body: some View {
        Form {
            LabeledContent("Recording") {
                HStack {
                    Text(model.folders.isEmpty ? "None chosen" : model.folders.map(\.lastPathComponent).joined(separator: " + "))
                        .foregroundStyle(model.folders.isEmpty ? .secondary : .primary)
                    Button("Choose…") { model.chooseFolders() }
                }
            }
            LabeledContent("Save in") {
                HStack {
                    Text(model.destination.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { model.chooseDestination() }
                }
            }
            Picker("Band", selection: $model.band) {
                Text("Recognise from the songs").tag(String?.none)
                ForEach(model.bands) { Text($0.name).tag(Optional($0.id)) }
            }
            TextField("Name", text: $model.name, prompt: Text("the date, and the R16's project name if set"))
            HStack {
                Spacer()
                if model.running { ProgressView().controlSize(.small) }
                Button("Import") { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.folders.isEmpty || model.running)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(model.log.joined(separator: "\n"))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(height: 160)
                .onChange(of: model.log.count) { proxy.scrollTo("end") }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .task { await model.loadBands() }
    }
}

@MainActor
final class ImportModel: ObservableObject {
    @Published var folders: [URL] = []
    @Published var destination: URL
    @Published var band: String?
    @Published var bands: [Band] = []
    @Published var name = ""
    @Published var log: [String] = []
    @Published var running = false

    init() {
        let saved = UserDefaults.standard.string(forKey: "importDestination")
        destination = saved.map { URL(filePath: $0) } ?? Library.standardURL.appending(path: "Sessions")
    }

    func loadBands() async {
        do { bands = try await Helper.standard.run("bands", [String: String](), as: BandList.self).bands }
        catch { log.append("Couldn't list the bands: \(error.localizedDescription)") }
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose an R16 project folder (or several, recorded one after another)"
        if panel.runModal() == .OK { folders = panel.urls.sorted { $0.lastPathComponent < $1.lastPathComponent } }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            destination = url
            UserDefaults.standard.set(url.path, forKey: "importDestination")
        }
    }

    func start() {
        running = true
        log = []
        let folders = folders, dest = destination
        let options = Importer.Options(band: band, name: name.isEmpty ? nil : name)
        Task {
            do {
                try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
                let url = try await Importer.importRecording(folders, into: dest, options: options) { line in
                    Task { @MainActor in self.log.append(line) }
                }
                try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                self.folders = []
                self.name = ""
            } catch {
                log.append("Import failed: \(error.localizedDescription)")
            }
            running = false
        }
    }
}
