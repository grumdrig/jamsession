import AppKit
import JamSessionCore
import SwiftUI

/// File > Publish…: exports the session's shared songs as MP3s into the band's
/// snowmound.com album folder (or a folder you choose), replacing what the
/// session published there before, and adds its songs to the band's library.
@MainActor
final class PublishModel: ObservableObject {
    let controller: SessionController
    @Published var band: Band?
    @Published var loadingBand = true
    @Published var target: Publisher.Target?
    @Published var plan: Publisher.Plan?
    @Published var planError: String?
    @Published var learn = true
    @Published var running = false
    @Published var progress: Publisher.Progress?
    @Published var result: String?
    @Published var failure: String?

    init(controller: SessionController) {
        self.controller = controller
        // Testing with a stand-in publish folder: leave the real song library alone.
        if UserDefaults.standard.string(forKey: "publishRoot") != nil { learn = false }
        Task {
            await loadBand()
            if UserDefaults.standard.bool(forKey: "testPublishGo") { publish() }   // for testing
        }
    }

    var session: Session { controller.session }

    /// For testing: -publishRoot <folder> stands in for the band's publish folder.
    var publishRoot: URL? {
        if let p = UserDefaults.standard.string(forKey: "publishRoot") { return URL(filePath: p) }
        return band?.publishDir.map { URL(filePath: $0) }
    }

    private func loadBand() async {
        if let id = session.band {
            let bands = (try? await Helper.standard.run("bands", [String: String](), as: BandList.self).bands) ?? []
            band = bands.first { $0.id == id }
        }
        loadingBand = false
        if let root = publishRoot { target = .album(Publisher.albumFolder(session, in: root)) }
        replan()
    }

    /// Works out what publishing would do (after any change).
    func replan() {
        guard let target else { plan = nil; return }
        if case .album = target, let root = publishRoot {   // follow the album folder's name
            self.target = .album(Publisher.albumFolder(session, in: root))
        }
        do {
            plan = try Publisher.plan(session, artist: band?.name ?? session.band ?? "Unknown", target: self.target!)
            planError = nil
        } catch {
            plan = nil
            planError = error.localizedDescription
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose a folder to export the songs to"
        if panel.runModal() == .OK, let url = panel.url {
            target = .folder(url)
            replan()
        }
    }

    func useAlbum() {
        if let root = publishRoot { target = .album(Publisher.albumFolder(session, in: root)) }
        replan()
    }

    func publish() {
        guard let plan, let package = controller.packageURL, !running else { return }
        running = true
        failure = nil
        let session = self.session
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<[String: URL], Error> in
                Result {
                    // Testing with a stand-in publish folder: delete rather than fill the Trash.
                    let testing = UserDefaults.standard.string(forKey: "publishRoot") != nil
                    return try Publisher.run(plan, session: session, package: package, trash: { url in
                        if testing { try FileManager.default.removeItem(at: url) }
                        else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                    }) { p in
                        Task { @MainActor in self?.progress = p }
                    }
                }
            }.value
            guard let self else { return }
            switch outcome {
            case .failure(let e):
                failure = e.localizedDescription
                running = false
            case .success(let files):
                record(files, adopted: plan.adopted)
                var summary = "Published \(files.count) song\(files.count == 1 ? "" : "s") to \(plan.target.url.path(percentEncoded: false))"
                if !plan.trash.isEmpty { summary += "; the \(plan.trash.count) MP3s there before are in the Trash" }
                summary += "."
                if learn { summary += " " + (await learnSongs(package)) }
                result = summary
                running = false
            }
        }
    }

    /// Notes where each song was published, and the IDs taken over from MP3s
    /// musicbiz published (so they keep their plays and votes).
    private func record(_ files: [String: URL], adopted: [String: String]) {
        let now = Date()
        controller.modify("Publish") { s in
            for (i, song) in s.songs.enumerated() {
                if let url = files[song.id] { s.songs[i].published = Session.Published(path: url.path, date: now) }
                if let id = adopted[song.id] { s.songs[i].id = id }
            }
        }
        if let id = controller.selectedSongID, let new = adopted[id] { controller.selectedSongID = new }
    }

    private func learnSongs(_ package: URL) async -> String {
        do {
            guard let req = try session.learnRequest(package: package) else { return "No songs to add to the library." }
            let r = try await Helper.standard.run("learn", req, as: LearnResult.self)
            return "Added \(r.learned.count) song\(r.learned.count == 1 ? "" : "s") to the band's library"
                + (r.skipped.isEmpty ? "." : " (skipped \(r.skipped.joined(separator: ", "))).")
        } catch {
            return "Couldn't add the songs to the library: \(error.localizedDescription)"
        }
    }
}

struct PublishView: View {
    @ObservedObject var model: PublishModel
    @ObservedObject var document: SessionDocument
    @Environment(\.dismiss) private var dismiss

    var session: Session { document.session }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Publish “\(session.name)”").font(.title2.weight(.semibold))
            if model.loadingBand {
                ProgressView("Looking up the band…").controlSize(.small)
            } else {
                destination
                albumFields
                Divider()
                songList
            }
            if let failure = model.failure {
                Text(failure).foregroundStyle(.red).textSelection(.enabled)
            }
            if let r = model.result {
                Text(r).font(.callout).foregroundStyle(.green).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(18)
        .frame(width: 640, height: 600)
        .onChange(of: document.session) { if !model.running { model.replan() } }
    }

    var destination: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("To:").frame(width: 100, alignment: .trailing)
                if let target = model.target {
                    Text(target.url.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if case .album = target { Text("(album)").foregroundStyle(.secondary) }
                } else {
                    Text(session.band == nil ? "This session has no band, so there's no album folder: choose a folder."
                                             : "The band has no publish_dir: choose a folder.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if case .folder = model.target, model.publishRoot != nil {
                    Button("Album Folder") { model.useAlbum() }
                }
                Button("Choose Folder…") { model.chooseFolder() }
            }
        }
        .disabled(model.running)
    }

    var albumFields: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text("Album folder:").gridColumnAlignment(.trailing).frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: session.name, value: session.destination) { v in
                    model.controller.modify("Change Album Folder") { $0.destination = v }
                }
            }
            GridRow {
                Text("Title:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: session.destination ?? session.name, value: session.title) { v in
                    model.controller.modify("Change Album Title") { $0.title = v }
                }
            }
            GridRow {
                Text("Disc:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "none (for an album of several sessions: 1, 2…)",
                                 value: session.disc.map(String.init)) { v in
                    model.controller.modify("Change Disc") { $0.disc = v.flatMap { Int($0) }.flatMap { (1...99).contains($0) ? $0 : nil } }
                }
            }
            GridRow(alignment: .top) {
                Text("Notes:").frame(width: 100, alignment: .trailing)
                SessionTextField(placeholder: "shown with the album", value: session.notes, multiline: true) { v in
                    model.controller.modify("Change Album Notes") { $0.notes = v }
                }
            }
        }
        .disabled(model.running)
    }

    var songList: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.planError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            } else if let plan = model.plan {
                let unshared = session.songs.count - plan.items.count
                Text("\(plan.items.count) songs" + (unshared > 0 ? " (\(unshared) not shared)" : "")
                     + (plan.trash.isEmpty ? "" : "; replaces \(plan.trash.count) MP3s this session published there before"))
                    .font(.callout).foregroundStyle(.secondary)
                List(plan.items) { item in
                    HStack {
                        Text(item.filename).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if item.siteID != item.songID {
                            Text("keeps the plays of \(item.replaces ?? "the old one")").font(.caption).foregroundStyle(.green)
                        } else if let r = item.replaces {
                            Text(r == item.filename ? "update" : "replaces \(r)").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("new").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(minHeight: 160)
                ForEach(Array(Set(plan.warnings)).sorted(), id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    var footer: some View {
        HStack {
            Toggle("Add fingerprinted songs to the band's song library", isOn: $model.learn)
                .disabled(model.running || session.band == nil)
            Spacer()
            if model.running {
                if let p = model.progress {
                    ProgressView(value: Double(p.done), total: Double(max(1, p.total))).frame(width: 120)
                    Text(p.message).font(.caption).lineLimit(1).frame(width: 160, alignment: .leading)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if model.result != nil {
                Button("Show in Finder") {
                    if let url = model.target?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.running)
                Button("Publish") { model.publish() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.plan == nil || model.plan?.items.isEmpty == true || model.running
                              || model.controller.packageURL == nil)
            }
        }
    }
}

/// A text field for one of the session's settings, committed on Return or
/// clicking away; empty means none.
struct SessionTextField: View {
    let placeholder: String
    let value: String?
    var multiline = false
    let commit: (String?) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $draft, axis: multiline ? .vertical : .horizontal)
            .lineLimit(multiline ? 2...4 : 1...1)
            .focused($focused)
            .onAppear { draft = value ?? "" }
            .onChange(of: value) { if !focused { draft = value ?? "" } }
            .onChange(of: focused) { if !focused { save() } }
            .onSubmit { save() }
    }

    private func save() {
        let v = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = v.isEmpty ? nil : v
        if new != value { commit(new) }
    }
}

/// The sheet, owning its model for as long as it's open.
struct PublishSheet: View {
    @StateObject private var model: PublishModel
    let document: SessionDocument

    init(controller: SessionController, document: SessionDocument) {
        _model = StateObject(wrappedValue: PublishModel(controller: controller))
        self.document = document
    }

    var body: some View { PublishView(model: model, document: document) }
}
